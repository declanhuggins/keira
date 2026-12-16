import XCTest
@testable import KEIRA

final class LibraryGridMetricsTests: XCTestCase {
    func testEachZoomNotchChangesExactlyOneColumn() {
        for width in stride(from: 212.0, through: 4096, by: 0.5) {
            let stops = LibraryGridMetrics.ZoomStops(for: width)
            for index in 0...stops.lastIndex {
                let target = stops.preferredWidth(at: index)
                XCTAssertTrue(LibraryGridMetrics.zoomRange.contains(target))
                XCTAssertEqual(stops.index(for: target), index, "width \(width), target \(target)")
            }
        }
    }

    func testZoomReflectsCurrentViewportWithoutRewritingSavedPreference() {
        let grid = LibraryGridMetrics.ZoomStops(for: 820)
        XCTAssertEqual(grid.most, 5)
        XCTAssertEqual(grid.fewest, 2)
        XCTAssertEqual(grid.index(for: 232), 2)
        XCTAssertEqual(grid.preferredWidth(at: 0), 144)
        XCTAssertEqual(grid.preferredWidth(at: 3), 352)
        XCTAssertEqual(LibraryGridMetrics.ZoomStops(for: 304).lastIndex, 0)
        XCTAssertEqual(LibraryGridMetrics.ZoomStops(for: 707).index(for: 232), 1)
    }

    func testColumnCountFillsRepresentativeLibraryWidths() {
        XCTAssertEqual(LibraryGridMetrics.columnCount(for: 216), 1)
        XCTAssertEqual(LibraryGridMetrics.columnCount(for: 300), 1)
        XCTAssertEqual(LibraryGridMetrics.columnCount(for: 360), 1)
        XCTAssertEqual(LibraryGridMetrics.columnCount(for: 500), 2)
        XCTAssertEqual(LibraryGridMetrics.columnCount(for: 707), 3)
        XCTAssertEqual(LibraryGridMetrics.columnCount(for: 1_019), 4)
    }

    func testColumnsMatchCalculatedCount() {
        for width in [216.0, 360.0, 500.0, 707.0, 1_019.0] {
            XCTAssertEqual(
                LibraryGridMetrics.columns(for: width).count,
                LibraryGridMetrics.columnCount(for: width)
            )
        }
    }

    func testCompactExpansionUsesProposedWidthBeforeFirstSettledMeasurement() {
        let width = LibraryGridMetrics.layoutWidth(settled: 0, proposed: 663)
        let columns = LibraryGridMetrics.columns(for: width, preferredWidth: 144, freezesCellWidth: true)
        XCTAssertEqual(columns.count, 4)
        for column in columns {
            guard case let .fixed(side) = column.size else { return XCTFail("Expected a stable tile width") }
            XCTAssertEqual(side, 148.75)
        }
    }

    func testSettledGridDoesNotReadTransientProposals() {
        func transientWidth() -> CGFloat {
            XCTFail("Live resizing should only publish column changes")
            return 0
        }
        XCTAssertEqual(LibraryGridMetrics.layoutWidth(settled: 707, proposed: transientWidth()), 707)
    }

    func testFrozenColumnsPreserveSettledCardWidth() {
        XCTAssertEqual(LibraryGridMetrics.cellWidth(for: 707), 217)
        XCTAssertEqual(
            LibraryGridMetrics.columns(for: 707, freezesCellWidth: true).count,
            3
        )
    }

    func testLiveDragReflowsAtColumnBoundariesWithoutPublishingEveryPixel() {
        typealias Measurement = LibraryGridMetrics.Measurement
        func drag(_ width: CGFloat) -> Measurement {
            .resolve(CGSize(width: width, height: 600), preferredWidth: 248,
                     live: true, transitioning: true)
        }
        XCTAssertEqual(drag(500), .live(columns: 2))
        XCTAssertEqual(drag(500), drag(550))
        XCTAssertEqual(drag(707), .live(columns: 3))
        XCTAssertEqual(drag(1019), .live(columns: 4))
        XCTAssertEqual(drag(360), .live(columns: 1))
        for column in LibraryGridMetrics.liveColumns(3) {
            guard case .flexible = column.size else { return XCTFail("Pinned live tile") }
        }
    }

    func testOnlyProgrammaticTransitionsHoldLayoutUntilSettlement() {
        typealias Measurement = LibraryGridMetrics.Measurement
        let size = CGSize(width: 920, height: 560)
        XCTAssertEqual(Measurement.resolve(size, preferredWidth: 248, live: false,
                                           transitioning: true), .frozen)
        XCTAssertEqual(Measurement.resolve(size, preferredWidth: 248, live: false,
                                           transitioning: false), .settled(size))
    }

    func testMinimumContainerExactlyFitsOneLegibleCard() {
        XCTAssertEqual(LibraryGridMetrics.minimumCellWidth, 180)
        XCTAssertEqual(LibraryGridMetrics.idealCellWidth, 248)
        XCTAssertEqual(LibraryGridMetrics.minimumContainerWidth, 212)
        XCTAssertEqual(
            LibraryGridMetrics.minimumContainerWidth,
            LibraryGridMetrics.minimumCellWidth + 2 * LibraryGridMetrics.horizontalInset
        )
    }

    func testSecondColumnAppearsOnlyWhenBothMinimumCardsFit() {
        XCTAssertEqual(LibraryGridMetrics.columnCount(for: 409.9), 1)
        XCTAssertEqual(LibraryGridMetrics.columnCount(for: 410), 2)
    }

    func testZoomKeepsFrozenLayoutAndNavigationInSync() {
        for width: CGFloat in [144, 248, 352] {
            let count = LibraryGridMetrics.columnCount(for: 707, preferredWidth: width)
            let columns = LibraryGridMetrics.columns(for: 707, preferredWidth: width, freezesCellWidth: true)
            XCTAssertEqual(columns.count, count)
            let cell = LibraryGridMetrics.cellWidth(for: 707, preferredWidth: width)
            XCTAssertEqual(cell * CGFloat(count) + CGFloat(count - 1) * 12 + 32, 707, accuracy: 0.01)
        }
        XCTAssertEqual(LibraryGridMetrics.columnCount(for: 707, preferredWidth: 144), 4)
        XCTAssertEqual(LibraryGridMetrics.columnCount(for: 707, preferredWidth: 352), 2)
    }

    func testEmptyStateContentStaysInsideMinimumLibraryWidth() {
        let containerWidth = LibraryGridMetrics.minimumContainerWidth
        let contentWidth = LibraryEmptyStateLayout.contentWidth(for: containerWidth)

        XCTAssertEqual(contentWidth, 180)
        XCTAssertLessThanOrEqual(
            contentWidth + (2 * LibraryEmptyStateLayout.horizontalInset),
            containerWidth
        )
    }

    func testEmptyStateContentUsesMaximumWidthInWideLibraries() {
        XCTAssertEqual(
            LibraryEmptyStateLayout.contentWidth(for: 1_200),
            LibraryEmptyStateLayout.maximumContentWidth
        )
    }
}
