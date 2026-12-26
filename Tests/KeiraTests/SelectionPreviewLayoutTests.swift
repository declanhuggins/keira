import AppKit
import SwiftUI
import XCTest
@testable import Keira

@MainActor
final class SelectionPreviewLayoutTests: XCTestCase {
    func testChangingSelectionDoesNotMoveTheActionsAtAnyInspectorWidth() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let projects = (0..<1_208).map { index in
            WallpaperProject(id: String(index), directoryURL: directory, title: "Preview \(index)", kind: .scene)
        }
        for width: CGFloat in [272, 320, 408] {
            func strip(_ count: Int) -> some View {
                SelectionPreviewStrip(projects: Array(projects.prefix(count)), contentRevision: 0)
                    .frame(width: width)
            }
            let host = NSHostingView(rootView: strip(2))
            let initial = host.fittingSize
            XCTAssertEqual(initial.width, width, accuracy: 0.5)
            XCTAssertEqual(initial.height, SelectionPreviewStrip.side, accuracy: 0.5)
            for count in [3, 4, 5, projects.count, 4, 2] {
                host.rootView = strip(count)
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.fittingSize, initial, "Selection of \(count) at \(width) points")
            }
        }
    }

    func testQueuedClicksUseModifiersFromTheClick() throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: [.command, .shift, .option],
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
        XCTAssertEqual(LibrarySelectionModifiers(event: event), [.command, .shift])
    }
}
