import AppKit
import SwiftUI
import XCTest
@testable import Keira

final class WallpaperSelectionButtonTests: XCTestCase {
    @MainActor
    func testFirstClickSelectsBeforeSecondClickAndDoubleClickAppliesOnce() throws {
        let app = NSApplication.shared
        var selections: [Int] = []
        var applications: [Int] = []
        let strip = HStack(spacing: 0) {
            ForEach(0..<2) { id in
                WallpaperSelectionButton(
                    select: { selections.append(id) },
                    apply: { applications.append(id) }
                ) {
                    Color.gray.frame(width: 64, height: 64).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .wallpaperContextMenu { Button("Apply") {} }
            }
        }

        let window = NSWindow(
            contentRect: NSRect(x: -15000, y: -15000, width: 128, height: 64),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        let host = NSHostingView(rootView: strip)
        window.contentView = host
        window.alphaValue = 0
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()

        func click(tile: Int, count: Int = 1) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: 32 + tile * 64, y: 32), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: count,
                    clickCount: count, pressure: type == .leftMouseDown ? 1 : 0
                ))
                // Dispatch through the test application so currentEvent carries
                // AppKit's click count. No events leave this process.
                app.postEvent(event, atStart: true)
                let queued = try XCTUnwrap(app.nextEvent(
                    matching: type == .leftMouseDown ? .leftMouseDown : .leftMouseUp,
                    until: .distantPast, inMode: .default, dequeue: true
                ))
                app.sendEvent(queued)
            }
        }

        try click(tile: 0)
        XCTAssertEqual(selections, [0])
        try click(tile: 1)
        try click(tile: 0)
        XCTAssertEqual(selections, [0, 1, 0])
        XCTAssertTrue(applications.isEmpty)
        try click(tile: 0, count: 2)
        XCTAssertEqual(applications, [0])
        XCTAssertEqual(selections, [0, 1, 0])
    }

    func testOnlyGridAndTrayThumbnailsWaitForScrollingToSettle() {
        XCTAssertEqual(ProjectPreviewRetentionPolicy.pinned.highResolutionDelay, .zero)
        XCTAssertGreaterThan(ProjectPreviewRetentionPolicy.evictable.highResolutionDelay, .zero)
    }
}
