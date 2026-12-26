import AppKit
import SwiftUI
import XCTest
@testable import Keira

@MainActor
final class FavoriteButtonTests: XCTestCase {
    func testCardBadgesUseTheFavoriteButtonFootprint() {
        let favorite = NSHostingView(rootView: FavoriteButton(
            isFavorite: true, placement: .card, projectTitle: "Test", action: {}
        )).fittingSize
        XCTAssertEqual(NSHostingView(rootView: WorkshopApprovalBadge()).fittingSize, favorite)
        for status in [WallpaperPreviewStatus.active, .loading, .failed("Could not apply")] {
            let badge = WallpaperPreviewStatusBadge(status: status)
            XCTAssertEqual(NSHostingView(rootView: badge).fittingSize, favorite)
        }
        for symbol in ["rectangle.stack.fill", "person.fill", "checkmark"] {
            let badge = WallpaperCardBadge(symbol: symbol, label: "Test")
            XCTAssertEqual(NSHostingView(rootView: badge).fittingSize, favorite)
        }
    }

    func testTogglingDoesNotResizeAnyFavoriteButton() {
        for placement: FavoriteButton.Placement in [.card, .inspector, .menuBar] {
            let view = NSHostingView(rootView: FavoriteButton(
                isFavorite: false, placement: placement, projectTitle: "Test", action: {}
            ))
            let size = view.fittingSize
            XCTAssertEqual(size.height, placement == .card ? 26 : 28, accuracy: 0.01)
            XCTAssertEqual(size.width, size.height, accuracy: 0.01)
            view.rootView = FavoriteButton(
                isFavorite: true, placement: placement, projectTitle: "Test", action: {}
            )
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.fittingSize, size)
        }
    }
}
