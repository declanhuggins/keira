import XCTest
@testable import KEIRA

final class WallpaperPropertyBatchingTests: XCTestCase {
    func testLargePropertyCollectionsExpandInBoundedBatches() {
        let total = 368

        let initial = WallpaperPropertyBatching.visibleCount(total: total)
        let expanded = WallpaperPropertyBatching.expandedVisibleCount(
            total: total,
            currentlyVisible: initial
        )

        XCTAssertEqual(initial, WallpaperPropertyBatching.batchSize)
        XCTAssertEqual(expanded, WallpaperPropertyBatching.batchSize * 2)
    }

    func testFinalPropertyBatchNeverExceedsCollection() {
        XCTAssertEqual(
            WallpaperPropertyBatching.expandedVisibleCount(total: 40, currentlyVisible: 32),
            40
        )
        XCTAssertEqual(WallpaperPropertyBatching.visibleCount(total: 0), 0)
    }
}
