import CoreGraphics
import XCTest
@testable import Keira

final class WallpaperDescriptionExpansionMetricsTests: XCTestCase {
    func testShortMeasuredDescriptionDoesNotOfferExpansion() {
        XCTAssertFalse(
            WallpaperDescriptionExpansionMetrics.isTruncated(
                blockCount: 1,
                collapsedTextHeights: [0: 54],
                fullTextHeights: [0: 54]
            )
        )
    }

    func testRenderedTextTallerThanCollapsedTextOffersExpansion() {
        XCTAssertTrue(
            WallpaperDescriptionExpansionMetrics.isTruncated(
                blockCount: 1,
                collapsedTextHeights: [0: 108],
                fullTextHeights: [0: 180]
            )
        )
    }

    func testHiddenDocumentBlocksOfferExpansionWithoutTextMeasurement() {
        XCTAssertTrue(
            WallpaperDescriptionExpansionMetrics.isTruncated(
                blockCount: WallpaperDescriptionExpansionMetrics.collapsedBlockLimit + 1,
                collapsedTextHeights: [:],
                fullTextHeights: [:]
            )
        )
    }

    func testIncompleteOrSubpixelMeasurementDoesNotCreateFalsePositive() {
        XCTAssertFalse(
            WallpaperDescriptionExpansionMetrics.isTruncated(
                blockCount: 1,
                collapsedTextHeights: [:],
                fullTextHeights: [0: 200]
            )
        )
        XCTAssertFalse(
            WallpaperDescriptionExpansionMetrics.isTruncated(
                blockCount: 1,
                collapsedTextHeights: [0: 100],
                fullTextHeights: [0: 100.4]
            )
        )
    }

    func testCollapsedContentStopsBeforeBlockFollowingTruncatedText() {
        XCTAssertEqual(
            WallpaperDescriptionExpansionMetrics.collapsedVisibleBlockCount(
                blockCount: 3,
                textBlockIndices: [0, 2],
                collapsedTextHeights: [0: 108],
                fullTextHeights: [0: 126]
            ),
            1
        )
    }

    func testCollapsedContentCanShowFollowingImageAfterShortTextIsMeasured() {
        XCTAssertEqual(
            WallpaperDescriptionExpansionMetrics.collapsedVisibleBlockCount(
                blockCount: 3,
                textBlockIndices: [0, 2],
                collapsedTextHeights: [0: 90],
                fullTextHeights: [0: 90]
            ),
            2
        )
    }

    func testCollapsedContentWaitsForTextMeasurementBeforeShowingFollowingBlock() {
        XCTAssertEqual(
            WallpaperDescriptionExpansionMetrics.collapsedVisibleBlockCount(
                blockCount: 3,
                textBlockIndices: [0, 2],
                collapsedTextHeights: [:],
                fullTextHeights: [:]
            ),
            1
        )
    }
}
