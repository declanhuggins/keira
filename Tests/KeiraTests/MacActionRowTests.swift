import AppKit
import SwiftUI
import XCTest
@testable import Keira

@MainActor
final class MacActionRowTests: XCTestCase {
    func testSettingsLabelAndActionHaveOneTargetAndRespectProgress() throws {
        var calls = 0
        let ready = SettingsActionRow("Additional folders", "Add…", "Add Library Folder…") { calls += 1 }
        try click(ready, at: [20, 155])
        XCTAssertEqual(calls, 2)
        try click(ready, at: [206, 269])
        XCTAssertEqual(calls, 4)

        let scanning = SettingsActionRow("Scan for changes", "Rescan", "Rescan Library",
                                         progress: "Scanning…") { calls += 1 }
        try click(scanning, at: [20, 155, 279])
        XCTAssertEqual(calls, 4)
        XCTAssertEqual(height(ready), height(scanning), accuracy: 1)
    }

    func testAddPickerAcceptsThumbnailTitleAndTrailingControlButNotIncludedItems() throws {
        let project = WallpaperProject(id: "fixture", directoryURL: URL(fileURLWithPath: "/fixture"),
                                       title: "Coast", kind: .image, contentRating: .everyone)
        var additions = 0
        let row = PlaylistPickerRow(project: project, revision: 1, included: false) { additions += 1 }
        try click(row, at: [20, 72, 160, 291])
        XCTAssertEqual(additions, 4)

        let included = PlaylistPickerRow(project: project, revision: 1, included: true) { additions += 1 }
        try click(included, at: [20, 72, 160, 291])
        XCTAssertEqual(additions, 4)
        XCTAssertEqual(height(row), height(included), accuracy: 1)
    }

    func testCollectionNameIsIndependentOfPlaybackAndEditing() throws {
        var plays = 0
        var edits = 0
        let playlist = WallpaperPlaylist(name: "Evenings", items: [.init(wallpaperID: "one")])
        let row = PlaylistManagerRow(playlist: playlist, playing: false,
                                     togglePlayback: { plays += 1 }, edit: { edits += 1 })
        try click(row, at: [12, 48, 150])
        XCTAssertEqual(plays, 0)
        XCTAssertEqual(edits, 0)
        try click(row, at: [243])
        XCTAssertEqual(plays, 1)
        XCTAssertEqual(edits, 0)
        try click(row, at: [283])
        XCTAssertEqual(plays, 1)
        XCTAssertEqual(edits, 1)
    }

    func testDiscoverShelfTitleAndShowAllShareOneAction() throws {
        var opened = 0
        let heading = WorkshopShelfHeading(title: "Top Rated This Year") { opened += 1 }
        try click(heading, at: [12, 175, 277])
        XCTAssertEqual(opened, 3)
    }

    func testEscapeClearsSearchWithoutClearingFiltersOrChangingScope() {
        let store = SteamWorkshopDiscoveryStore()
        store.openCreator(id: "123", name: "Artist")
        store.setFilterState(.included, for: "Nature")
        let scope = store.querySignature.scope
        let tags = store.requiredTags
        store.searchText = "coast"
        var cancelled = false
        let coordinator = KeiraToolbarSearchTextField.Coordinator(
            text: Binding(get: { store.searchText }, set: { store.searchText = $0 }),
            onCancel: { cancelled = true }
        )
        let field = KeiraToolbarSearchTextField.makeEditor()
        let editor = NSTextView()
        XCTAssertFalse(coordinator.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveLeft(_:))))
        XCTAssertEqual(store.searchText, "coast")
        XCTAssertTrue(coordinator.control(field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertTrue(cancelled)
        XCTAssertTrue(store.searchText.isEmpty)
        XCTAssertEqual(store.querySignature.scope, scope)
        XCTAssertEqual(store.requiredTags, tags)
    }

    private func height(_ row: some View) -> CGFloat {
        NSHostingView(rootView: row.frame(width: 300)).fittingSize.height
    }

    // Use only the test application's event queue. Never send system-wide clicks.
    private func click(_ row: some View, at positions: [CGFloat]) throws {
        let app = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -15000, y: -15000, width: 300, height: 44),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: row.frame(width: 300, height: 44))
        window.contentView = host
        window.alphaValue = 0
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        for x in positions {
            // AppKit controls may consume mouseUp inside mouseDown's tracking loop.
            for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: 22), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
                ))
                app.postEvent(event, atStart: true)
            }
            let down = try XCTUnwrap(app.nextEvent(matching: .leftMouseDown, until: .distantPast,
                                                   inMode: .default, dequeue: true))
            app.sendEvent(down)
            if let up = app.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
                app.sendEvent(up)
            }
        }
    }
}
