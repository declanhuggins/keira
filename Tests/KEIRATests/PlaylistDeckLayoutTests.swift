import XCTest
@testable import KEIRA

final class PlaylistTrayLayoutTests: XCTestCase {
    func testNarrowTrayKeepsPlaybackAndMovesSecondaryActionsIntoMenu() {
        let narrow = PlaylistTrayLayout(width: LibraryShellMetrics.minimumLibraryContentWidth)
        XCTAssertFalse(narrow.showsEdit)
        XCTAssertFalse(narrow.showsAdd)
        XCTAssertTrue(PlaylistTrayLayout(width: 450).showsEdit)
        XCTAssertTrue(PlaylistTrayLayout(width: 720).showsAdd)
    }

    func testFilmstripCanReachAll154WallpapersWithoutSkipping() {
        let layout = PlaylistTrayLayout(width: 730)
        XCTAssertNil(layout.pageTarget(from: 0, count: 154, forward: false))
        var index = 0
        while let next = layout.pageTarget(from: index, count: 154, forward: true) {
            XCTAssertGreaterThan(next, index)
            XCTAssertLessThanOrEqual(next - index, layout.page)
            guard next > index else { return }
            index = next
        }
        XCTAssertEqual(index, 154 - layout.page)
        XCTAssertEqual(layout.pageTarget(from: index, count: 154, forward: false), index - layout.page)
    }

    func testWholeTilesFitBetweenPageArrows() {
        for width: CGFloat in [216, 390, 540, 726, 730, 1280] {
            let layout = PlaylistTrayLayout(width: width)
            XCTAssertGreaterThanOrEqual(layout.tileWidth, PlaylistTrayLayout.previewSide)
            let tiles = CGFloat(layout.page) * layout.tileWidth
            let gaps = CGFloat(layout.page - 1) * PlaylistTrayLayout.spacing
            XCTAssertEqual(tiles + gaps + 2 * PlaylistTrayLayout.arrowWidth, width, accuracy: 0.001)
        }
    }

    func testNoPagingForShortListsAndSingleRemainingStep() {
        let layout = PlaylistTrayLayout(width: 216)
        XCTAssertNil(layout.pageTarget(from: 0, count: 0, forward: true))
        XCTAssertNil(layout.pageTarget(from: 0, count: 1, forward: true))
        XCTAssertNil(layout.pageTarget(from: 0, count: 2, forward: true))
        XCTAssertEqual(layout.pageTarget(from: 0, count: 3, forward: true), 1)
    }
}
