import AppKit
import SwiftUI
import XCTest
@testable import Keira

final class TitlebarControlsInstallerTests: XCTestCase {
    @MainActor
    func testNavigationClearanceDisappearsWhenSidebarReachesTrafficLights() async throws {
        typealias Installer = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 620),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.toolbar = NSToolbar(identifier: "SidebarTitleSpacing")
        window.toolbarStyle = .unified
        let installer = Installer(showsSidebarButton: true, contentLeadingEdge: 262, trailingWidth: 0,
                                  trailingControls: AnyView(EmptyView()), onToggleSidebar: {})
        installer.navigationClearance = 10
        window.contentView = installer
        defer { window.orderOut(nil) }
        await Task.yield()
        let shell = try XCTUnwrap(window.titlebarAccessoryViewControllers.first {
            $0.layoutAttribute == .leading
        }?.view as? Installer.LeadingAccessoryShell)
        for edge: CGFloat in [262, 134, 129, 124, 0, 210] {
            installer.setTrackedContentLeadingEdge(edge)
            shell.layoutSubtreeIfNeeded()
            XCTAssertEqual(shell.host.frame.width, 36)
            XCTAssertEqual(shell.host.frame.maxX, max(36, edge - 90 - 8))
            XCTAssertEqual(shell.frame.width, max(36, edge - 90 - 8 + 10))
        }
    }

    @MainActor
    func testHistoryClearancePreservesSidebarButtonPosition() {
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        let shell = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView.LeadingAccessoryShell(host: host)
        for clearance: CGFloat in [0, 10, 0] {
            shell.navigationClearance = clearance
            shell.frame = CGRect(x: 0, y: 0, width: 146 + clearance, height: 52)
            shell.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.frame.maxX, 146)
        }
    }

    @MainActor
    func testSidebarButtonKeepsEightPointsInsideDivider() {
        for edge: CGFloat in [210, 280, 360] {
            let width = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView
                .leadingAccessoryWidth(contentLeadingEdge: edge)
            XCTAssertEqual(edge - (90 + width), 8)
            for origin: CGFloat in [0, 2, 8] {
                let fullScreenWidth = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView
                    .leadingAccessoryWidth(contentLeadingEdge: edge, accessoryOrigin: origin)
                XCTAssertEqual(edge - (origin + fullScreenWidth), 8)
            }
        }
    }

    @MainActor
    func testCollapsedSidebarKeepsFullScreenControlInset() {
        for origin: CGFloat in [0, 2, 8, 90] {
            let width = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView
                .leadingAccessoryWidth(contentLeadingEdge: 0, accessoryOrigin: origin)
            XCTAssertEqual(origin + width - 36, max(origin, 16))
        }
    }

    @MainActor
    func testSearchPressClearanceDoesNotWidenToolbarGap() {
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        let shell = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView
            .TrailingAccessoryShell(host: host)
        for width: CGFloat in [36, 120, 240, 36] {
            shell.leadingOverflow = ToolbarSearchMotion.leadingOverflow(for: width)
            shell.contentWidth = ToolbarSearchMotion.accessoryWidth(for: width)
            shell.frame = CGRect(x: 0, y: 0, width: shell.contentWidth, height: 52)
            shell.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.frame.maxX, shell.bounds.maxX)
            let leadingInset = host.frame.minX + ToolbarSearchMotion.pressInset
            XCTAssertEqual(host.frame.width - ToolbarSearchMotion.pressInset - 8, width)
            if width == 36 {
                XCTAssertEqual(leadingInset, 0)
                XCTAssertFalse(shell.clipsToBounds)
                XCTAssertFalse(shell.layer?.masksToBounds == true)
            } else {
                XCTAssertGreaterThanOrEqual(leadingInset, ToolbarSearchMotion.focusRingWidth)
            }
        }
        shell.leadingOverflow = 0
        shell.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.frame, shell.bounds)
        XCTAssertTrue(shell.clipsToBounds)
    }

    @MainActor
    func testLeadingAccessoryContentStaysRightAnchoredAsSidebarGrows() {
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        let shell = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView
            .LeadingAccessoryShell(host: host)
        shell.frame = CGRect(x: 0, y: 0, width: 156, height: 52)
        shell.layoutSubtreeIfNeeded()

        XCTAssertEqual(host.frame.origin.x, 120, accuracy: 0.001)
        XCTAssertEqual(host.frame.width, 36, accuracy: 0.001)
        XCTAssertEqual(host.frame.maxX, shell.bounds.maxX, accuracy: 0.001)
        XCTAssertEqual(host.frame.height, 52, accuracy: 0.001)
    }

    @MainActor
    func testTrailingAccessoryContentStaysRightAnchoredWhenAppKitExpandsShell() {
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        let shell = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView
            .TrailingAccessoryShell(host: host)
        shell.contentWidth = 580
        shell.frame = CGRect(x: 0, y: 0, width: 900, height: 52)
        shell.layoutSubtreeIfNeeded()

        XCTAssertEqual(host.frame.origin.x, 320, accuracy: 0.001)
        XCTAssertEqual(host.frame.width, 580, accuracy: 0.001)
        XCTAssertEqual(host.frame.height, 52, accuracy: 0.001)
    }

    @MainActor
    func testTrailingAccessoryBackdropTracksCollapsedBoundaryAcrossFullTitlebar()
        async throws
    {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 900, height: 700),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.toolbar = NSToolbar(identifier: "FullTitlebarBackdropTests")
        window.toolbarStyle = .unified
        let installer = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView(
            showsSidebarButton: true,
            contentLeadingEdge: 0,
            trailingWidth: 44,
            trailingBackdrop: AnyView(Color.black),
            trailingControls: AnyView(EmptyView()),
            onToggleSidebar: {}
        )

        window.contentView = installer
        await Task.yield()
        await Task.yield()

        let frame = try XCTUnwrap(installer.titlebarBackdropFrameInWindow)
        XCTAssertEqual(frame.minX, 0, accuracy: 0.5)
        XCTAssertEqual(frame.maxX, window.frame.width, accuracy: 0.5)
        XCTAssertEqual(frame.height, 52, accuracy: 0.5)
        XCTAssertTrue(installer.isLeadingAccessoryAboveBackdrop)
    }

    @MainActor
    func testCompactTitlebarBackdropStillSpansTheFullWindow() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 304, height: 700),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.toolbar = NSToolbar(identifier: "CompactTitlebarBackdropTests")
        window.toolbarStyle = .unified
        let installer = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView(
            showsSidebarButton: false,
            contentLeadingEdge: nil,
            trailingWidth: 44,
            trailingBackdrop: AnyView(Color.black),
            trailingControls: AnyView(EmptyView()),
            onToggleSidebar: {}
        )

        window.contentView = installer
        await Task.yield()
        await Task.yield()

        let frame = try XCTUnwrap(installer.titlebarBackdropFrameInWindow)
        XCTAssertEqual(frame.minX, 0, accuracy: 0.5)
        XCTAssertEqual(frame.maxX, window.frame.width, accuracy: 0.5)
        XCTAssertEqual(frame.height, 52, accuracy: 0.5)
    }

    @MainActor
    func testAccessoryInstallationWaitsForUnifiedToolbar() async {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 900, height: 700),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let installer = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView(
            showsSidebarButton: true,
            contentLeadingEdge: 210,
            trailingWidth: 44,
            trailingControls: AnyView(EmptyView()),
            onToggleSidebar: {}
        )

        window.contentView = installer
        await Task.yield()

        XCTAssertTrue(window.titlebarAccessoryViewControllers.isEmpty)

        window.toolbar = NSToolbar(identifier: "DelayedUnifiedToolbarTests")
        window.toolbarStyle = .unified

        let installed = expectation(description: "titlebar accessories installed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if window.titlebarAccessoryViewControllers.count == 2 {
                installed.fulfill()
            }
        }
        await fulfillment(of: [installed], timeout: 1)
        XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 2)
    }

    @MainActor
    func testCompactArrowsAcceptEveryClickInRapidSequence() {
        typealias Installer = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView
        let button = NSButton(title: "Navigation", target: nil, action: nil)
        // A detached NSButton has AXUnknown until AppKit attaches it to a window.
        button.setAccessibilityRole(.button)
        var gate = KeiraTitlebarDoubleClickGate()
        for identifier in [KeiraTitlebarDoubleClickGate.previousWallpaper, KeiraTitlebarDoubleClickGate.nextWallpaper] {
            button.setAccessibilityIdentifier(identifier)
            for count in 1...5 {
                XCTAssertFalse(gate.shouldSuppress(
                    eventType: .leftMouseDown,
                    clickCount: count,
                    isInsideInteractiveControl: Installer.shouldGateAccessibilityElement(button)
                ))
                XCTAssertFalse(gate.shouldSuppress(
                    eventType: .leftMouseUp,
                    clickCount: count,
                    isInsideInteractiveControl: false
                ))
            }
        }
        button.setAccessibilityIdentifier("keira.compact.expand")
        XCTAssertTrue(Installer.shouldGateAccessibilityElement(button))
    }

    func testDoubleClickGateSuppressesOnlyInteractiveControlSecondClick() {
        var gate = KeiraTitlebarDoubleClickGate()

        XCTAssertFalse(
            gate.shouldSuppress(
                eventType: .leftMouseDown,
                clickCount: 1,
                isInsideInteractiveControl: true
            )
        )
        XCTAssertFalse(gate.suppressesMouseUp)

        XCTAssertTrue(
            gate.shouldSuppress(
                eventType: .leftMouseDown,
                clickCount: 2,
                isInsideInteractiveControl: true
            )
        )
        XCTAssertTrue(gate.suppressesMouseUp)
        XCTAssertTrue(
            gate.shouldSuppress(
                eventType: .leftMouseUp,
                clickCount: 2,
                isInsideInteractiveControl: true
            )
        )
        XCTAssertFalse(gate.suppressesMouseUp)
    }

    func testDoubleClickGateLeavesEmptyTitlebarDoubleClickUntouched() {
        var gate = KeiraTitlebarDoubleClickGate()

        XCTAssertFalse(
            gate.shouldSuppress(
                eventType: .leftMouseDown,
                clickCount: 2,
                isInsideInteractiveControl: false
            )
        )
        XCTAssertFalse(
            gate.shouldSuppress(
                eventType: .leftMouseUp,
                clickCount: 2,
                isInsideInteractiveControl: false
            )
        )
        XCTAssertFalse(gate.suppressesMouseUp)
    }

    @MainActor
    func testGeometryRelayMovesAccessoryWithoutARepresentableUpdate() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 900, height: 700),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.toolbar = NSToolbar(identifier: "TitlebarGeometryRelayTests")
        window.toolbarStyle = .unified

        let relay = KeiraTitlebarGeometryRelay()
        let installer = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView(
            showsSidebarButton: true,
            contentLeadingEdge: 210,
            trailingWidth: 44,
            trailingControls: AnyView(EmptyView()),
            onToggleSidebar: {}
        )
        relay.connect(installer)
        window.contentView = installer
        await Task.yield()

        let trailing = try XCTUnwrap(
            window.titlebarAccessoryViewControllers.first {
                $0.layoutAttribute == .trailing
            }
        )
        XCTAssertEqual(trailing.view.frame.width, 690)

        relay.updateContentLeadingEdge(320)

        XCTAssertEqual(trailing.view.frame.width, 580)
        XCTAssertEqual(relay.contentLeadingEdge, 320)
        let shell = try XCTUnwrap(
            trailing.view as? KeiraTitlebarControlsInstaller<EmptyView>.InstallingView
                .TrailingAccessoryShell
        )
        shell.layoutSubtreeIfNeeded()
        XCTAssertEqual(shell.host.frame.minX, 0, accuracy: 0.001)
        XCTAssertEqual(shell.host.frame.width, 580, accuracy: 0.001)
        XCTAssertEqual(
            window.frame.width - shell.host.frame.width,
            320,
            accuracy: 0.001
        )
    }

    @MainActor
    func testUnifiedAccessoryKeepsIdentityWhileBoundaryAndContentChange()
        async throws
    {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 900, height: 700),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.toolbar = NSToolbar(identifier: "TitlebarControlsInstallerTests")
        window.toolbarStyle = .unified

        let installer = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView(
            showsSidebarButton: true,
            leadingControls: AnyView(Color.clear),
            contentLeadingEdge: 210,
            trailingWidth: 44,
            trailingControls: AnyView(EmptyView()),
            onToggleSidebar: {}
        )
        window.contentView = installer
        await Task.yield()

        XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 2)
        let leading = try XCTUnwrap(
            window.titlebarAccessoryViewControllers.first {
                $0.layoutAttribute == .leading
            }
        )
        let trailing = try XCTUnwrap(
            window.titlebarAccessoryViewControllers.first {
                $0.layoutAttribute == .trailing
            }
        )
        XCTAssertEqual(
            leading.view.frame.width,
            KeiraTitlebarControlsInstaller<EmptyView>.InstallingView
                .leadingAccessoryWidth(contentLeadingEdge: 210)
        )
        XCTAssertFalse(leading.view is NSHostingView<AnyView>)
        XCTAssertFalse(trailing.view is NSHostingView<AnyView>)
        let leadingHost = try XCTUnwrap(
            leading.view.subviews.first as? NSHostingView<AnyView>
        )
        let trailingHost = try XCTUnwrap(
            trailing.view.subviews.first as? NSHostingView<AnyView>
        )
        XCTAssertTrue(leadingHost.sizingOptions.isEmpty)
        XCTAssertTrue(trailingHost.sizingOptions.isEmpty)
        XCTAssertEqual(trailing.view.frame.width, 690)
        XCTAssertEqual(
            leading.view.frame.height,
            LibraryShellMetrics.unifiedToolbarHeight
        )
        XCTAssertEqual(
            trailing.view.frame.height,
            LibraryShellMetrics.unifiedToolbarHeight
        )
        let leadingShell = leading.view
        let trailingShell = trailing.view
        let originalContentLayoutRect = window.contentLayoutRect

        installer.update(
            showsSidebarButton: true,
            leadingControls: AnyView(Color.clear.opacity(0.5)),
            contentLeadingEdge: 0,
            trailingWidth: 44,
            trailingControls: AnyView(Color.clear),
            onToggleSidebar: {}
        )
        await Task.yield()

        XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 2)
        XCTAssertTrue(
            window.titlebarAccessoryViewControllers.contains { $0 === leading }
        )
        XCTAssertTrue(
            window.titlebarAccessoryViewControllers.contains { $0 === trailing }
        )
        XCTAssertTrue(leading.view === leadingShell)
        XCTAssertTrue(trailing.view === trailingShell)
        XCTAssertTrue(leading.view.subviews.first === leadingHost)
        XCTAssertTrue(trailing.view.subviews.first === trailingHost)
        XCTAssertEqual(leading.view.frame.width, 36)
        XCTAssertEqual(
            trailing.view.frame.width,
            window.frame.width - LibraryShellMetrics.sidebarButtonLeadingEdge
                - leading.view.frame.width - LibraryShellMetrics.unifiedToolbarTrailingInset
        )
        XCTAssertEqual(window.contentLayoutRect, originalContentLayoutRect)

        installer.update(
            showsSidebarButton: true,
            leadingControls: AnyView(Color.clear),
            contentLeadingEdge: 320,
            trailingWidth: 44,
            trailingControls: AnyView(Color.clear),
            onToggleSidebar: {}
        )
        await Task.yield()

        XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 2)
        XCTAssertTrue(
            window.titlebarAccessoryViewControllers.contains { $0 === leading }
        )
        XCTAssertTrue(
            window.titlebarAccessoryViewControllers.contains { $0 === trailing }
        )
        XCTAssertTrue(leading.view === leadingShell)
        XCTAssertTrue(trailing.view === trailingShell)
        XCTAssertTrue(leading.view.subviews.first === leadingHost)
        XCTAssertTrue(trailing.view.subviews.first === trailingHost)
        XCTAssertEqual(trailing.view.frame.width, 580)
        XCTAssertEqual(
            leading.view.frame.width,
            KeiraTitlebarControlsInstaller<EmptyView>.InstallingView
                .leadingAccessoryWidth(contentLeadingEdge: 320)
        )
        XCTAssertEqual(window.contentLayoutRect, originalContentLayoutRect)

        installer.update(
            showsSidebarButton: false,
            contentLeadingEdge: nil,
            trailingWidth: 44,
            trailingControls: AnyView(Color.clear),
            onToggleSidebar: {}
        )
        await Task.yield()

        XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 1)
        XCTAssertTrue(window.titlebarAccessoryViewControllers[0] === trailing)
        XCTAssertTrue(trailing.view === trailingShell)
        XCTAssertTrue(trailing.view.subviews.first === trailingHost)
        XCTAssertEqual(trailing.view.frame.width, 44)
        XCTAssertEqual(window.contentLayoutRect, originalContentLayoutRect)

        installer.tearDown()
        XCTAssertTrue(window.titlebarAccessoryViewControllers.isEmpty)
    }

    @MainActor
    @available(macOS 15.0, *)
    func testSynthesizedSidebarItemIsRemovedWithoutDisturbingAccessories()
        async throws
    {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 900, height: 700),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let toolbar = NSToolbar(identifier: "HiddenSidebarToolbarItemTests")
        let synthesizedIdentifier = NSToolbarItem.Identifier(
            "com.apple.SwiftUI.navigationSplitView.toggleSidebar"
        )
        let toolbarDelegate = SidebarItemToolbarDelegate(
            identifier: synthesizedIdentifier
        )
        toolbar.delegate = toolbarDelegate
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        let installer = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView(
            showsSidebarButton: true,
            contentLeadingEdge: 210,
            trailingWidth: 44,
            trailingControls: AnyView(EmptyView()),
            onToggleSidebar: {}
        )
        window.contentView = installer
        await Task.yield()

        let contentLayoutRect = window.contentLayoutRect
        let leading = try XCTUnwrap(
            window.titlebarAccessoryViewControllers.first {
                $0.layoutAttribute == .leading
            }
        )
        let trailing = try XCTUnwrap(
            window.titlebarAccessoryViewControllers.first {
                $0.layoutAttribute == .trailing
            }
        )

        for _ in 0..<3 {
            toolbar.insertItem(withItemIdentifier: synthesizedIdentifier, at: 0)
            await Task.yield()
            await Task.yield()
            XCTAssertFalse(
                toolbar.items.contains { $0.itemIdentifier == synthesizedIdentifier }
            )
            XCTAssertFalse(
                toolbar.visibleItems?.contains {
                    $0.itemIdentifier == synthesizedIdentifier
                } ?? false
            )
        }
        XCTAssertEqual(window.contentLayoutRect, contentLayoutRect)

        installer.update(
            showsSidebarButton: true,
            contentLeadingEdge: 210,
            trailingWidth: 44,
            trailingControls: AnyView(Color.clear),
            onToggleSidebar: {}
        )
        await Task.yield()

        XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 2)
        XCTAssertTrue(
            window.titlebarAccessoryViewControllers.contains { $0 === leading }
        )
        XCTAssertTrue(
            window.titlebarAccessoryViewControllers.contains { $0 === trailing }
        )
    }

    @MainActor
    func testSameBoundaryContentUpdatesNeverResizeAccessoryShell() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 900, height: 700),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.toolbar = NSToolbar(identifier: "StableAccessoryShellTests")
        window.toolbarStyle = .unified

        let installer = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView(
            showsSidebarButton: true,
            leadingControls: AnyView(Color.clear),
            contentLeadingEdge: 210,
            trailingWidth: 44,
            trailingControls: AnyView(EmptyView()),
            onToggleSidebar: {}
        )
        window.contentView = installer
        await Task.yield()

        let trailing = try XCTUnwrap(
            window.titlebarAccessoryViewControllers.first {
                $0.layoutAttribute == .trailing
            }
        )
        let originalFrame = trailing.view.frame
        let originalShell = trailing.view
        let originalHost = try XCTUnwrap(
            trailing.view.subviews.first as? NSHostingView<AnyView>
        )
        let originalContentLayoutRect = window.contentLayoutRect

        for iteration in 0..<50 {
            installer.update(
                showsSidebarButton: true,
                leadingControls: AnyView(
                    Color.clear.opacity(iteration.isMultiple(of: 2) ? 0 : 1)
                ),
                contentLeadingEdge: 210,
                trailingWidth: 44,
                trailingControls: AnyView(
                    Color.clear.opacity(iteration.isMultiple(of: 2) ? 0 : 1)
                ),
                onToggleSidebar: {}
            )
            XCTAssertTrue(trailing.view === originalShell)
            XCTAssertTrue(trailing.view.subviews.first === originalHost)
            XCTAssertEqual(trailing.view.frame, originalFrame)
        }
        await Task.yield()

        XCTAssertEqual(trailing.view.frame, originalFrame)
        XCTAssertEqual(window.contentLayoutRect, originalContentLayoutRect)
    }

    @MainActor
    func testUnifiedAccessoryClampsBoundaryAndPreservesMinimumContentWidth()
        async throws
    {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 300, height: 700),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .hidden
        window.toolbar = NSToolbar(identifier: "AdaptiveAccessoryWidthTests")
        window.toolbarStyle = .unified

        let installer = KeiraTitlebarControlsInstaller<EmptyView>.InstallingView(
            showsSidebarButton: true,
            leadingControls: AnyView(Color.clear),
            contentLeadingEdge: 210,
            trailingWidth: 44,
            trailingControls: AnyView(EmptyView()),
            onToggleSidebar: {}
        )
        window.contentView = installer
        await Task.yield()

        let leading = try XCTUnwrap(
            window.titlebarAccessoryViewControllers.first {
                $0.layoutAttribute == .leading
            }
        )
        let trailing = try XCTUnwrap(
            window.titlebarAccessoryViewControllers.first {
                $0.layoutAttribute == .trailing
            }
        )

        XCTAssertEqual(
            leading.view.frame.width,
            KeiraTitlebarControlsInstaller<EmptyView>.InstallingView
                .leadingAccessoryWidth(contentLeadingEdge: 210)
        )
        XCTAssertEqual(
            trailing.view.frame.width,
            LibraryShellMetrics.minimumModernTitlebarContentWidth
        )

        installer.update(
            showsSidebarButton: true,
            leadingControls: AnyView(Color.clear),
            contentLeadingEdge: 40,
            trailingWidth: 44,
            trailingControls: AnyView(Color.clear),
            onToggleSidebar: {}
        )
        await Task.yield()

        let minimumLeadingEdge = LibraryShellMetrics.sidebarButtonLeadingEdge
            + LibraryShellMetrics.unifiedToolbarControlDiameter
            + LibraryShellMetrics.unifiedToolbarTrailingInset
        XCTAssertEqual(
            trailing.view.frame.width,
            window.frame.width - minimumLeadingEdge
        )

        window.setFrame(
            NSRect(
                x: window.frame.minX,
                y: window.frame.minY,
                width: 496,
                height: window.frame.height
            ),
            display: false
        )
        await Task.yield()
        await Task.yield()

        installer.update(
            showsSidebarButton: true,
            leadingControls: AnyView(Color.clear),
            contentLeadingEdge: 210,
            trailingWidth: 44,
            trailingControls: AnyView(Color.clear),
            onToggleSidebar: {}
        )
        await Task.yield()

        XCTAssertEqual(
            leading.view.frame.width,
            KeiraTitlebarControlsInstaller<EmptyView>.InstallingView
                .leadingAccessoryWidth(contentLeadingEdge: 210)
        )
        XCTAssertEqual(trailing.view.frame.width, 286)

        let stableLeadingFrame = leading.view.frame
        let stableTrailingFrame = trailing.view.frame
        let stableContentLayoutRect = window.contentLayoutRect
        for iteration in 0..<50 {
            installer.update(
                showsSidebarButton: true,
                leadingControls: AnyView(
                    Color.clear.opacity(iteration.isMultiple(of: 2) ? 0 : 1)
                ),
                contentLeadingEdge: 210,
                trailingWidth: 44,
                trailingControls: AnyView(
                    Color.clear.opacity(iteration.isMultiple(of: 2) ? 1 : 0)
                ),
                onToggleSidebar: {}
            )
            XCTAssertEqual(leading.view.frame, stableLeadingFrame)
            XCTAssertEqual(trailing.view.frame, stableTrailingFrame)
            XCTAssertEqual(window.contentLayoutRect, stableContentLayoutRect)
        }
    }
}

@MainActor
private final class SidebarItemToolbarDelegate: NSObject, NSToolbarDelegate {
    private let identifier: NSToolbarItem.Identifier
    private let sidebarItem: NSToolbarItem

    init(identifier: NSToolbarItem.Identifier = .toggleSidebar) {
        self.identifier = identifier
        self.sidebarItem = NSToolbarItem(itemIdentifier: identifier)
        super.init()
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        itemIdentifier == identifier ? sidebarItem : nil
    }

    func toolbarAllowedItemIdentifiers(
        _ toolbar: NSToolbar
    ) -> [NSToolbarItem.Identifier] {
        [identifier]
    }
}
