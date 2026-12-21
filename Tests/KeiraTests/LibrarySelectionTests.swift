import XCTest
@testable import Keira

final class LibrarySelectionTests: XCTestCase {
    private let orderedIDs = ["alpha", "bravo", "charlie", "delta", "echo"]

    func testSelectFilteredResultsThenClearFiltersAndDeselect() {
        let filtered = LibrarySelectionReducer.bulkSelection(
            .selectAll, orderedIDs: ["bravo", "delta"], primaryID: "delta"
        )
        let expanded = LibrarySelectionReducer.reconcile(
            filtered, orderedIDs: orderedIDs, selectsFirstWhenEmpty: true
        )
        XCTAssertEqual(expanded.selectedIDs, ["bravo", "delta"])
        XCTAssertEqual(expanded.primaryID, "delta")
        let cleared = LibrarySelectionReducer.bulkSelection(
            .deselectAll, orderedIDs: orderedIDs, primaryID: expanded.primaryID
        )
        XCTAssertTrue(cleared.selectedIDs.isEmpty)
        XCTAssertNil(cleared.primaryID)
        XCTAssertNil(cleared.anchorID)
    }

    func testSelectionShortcutsRequireOnlyCommand() {
        let route = WallpaperGridKeyboardRouting.selectionCommand
        XCTAssertEqual(route("a", .command), .selectAll)
        XCTAssertEqual(route("D", [.capsLock, .command]), .deselectAll)
        XCTAssertNil(route("a", []))
        XCTAssertNil(route("d", [.command, .shift]))
        XCTAssertNil(route("a", [.command, .option]))
        XCTAssertNil(route("f", .command))
    }

    func testPlainSelectionReplacesExistingSelection() {
        let result = LibrarySelectionReducer.select(
            "charlie",
            orderedIDs: orderedIDs,
            current: LibrarySelectionResult(
                selectedIDs: ["alpha", "bravo"],
                primaryID: "bravo",
                anchorID: "alpha"
            ),
            modifiers: []
        )

        XCTAssertEqual(result.selectedIDs, ["charlie"])
        XCTAssertEqual(result.primaryID, "charlie")
        XCTAssertEqual(result.anchorID, "charlie")
    }

    func testCommandClickTogglesWithoutDiscardingOtherItems() {
        var result = LibrarySelectionReducer.select(
            "charlie",
            orderedIDs: orderedIDs,
            current: LibrarySelectionResult(
                selectedIDs: ["alpha"],
                primaryID: "alpha",
                anchorID: "alpha"
            ),
            modifiers: [.command]
        )
        XCTAssertEqual(result.selectedIDs, ["alpha", "charlie"])
        XCTAssertEqual(result.primaryID, "charlie")

        result = LibrarySelectionReducer.select(
            "charlie",
            orderedIDs: orderedIDs,
            current: result,
            modifiers: [.command]
        )
        XCTAssertEqual(result.selectedIDs, ["alpha"])
        XCTAssertEqual(result.primaryID, "alpha")
    }

    func testShiftClickSelectsInclusiveAnchorRange() {
        let result = LibrarySelectionReducer.select(
            "delta",
            orderedIDs: orderedIDs,
            current: LibrarySelectionResult(
                selectedIDs: ["bravo"],
                primaryID: "bravo",
                anchorID: "bravo"
            ),
            modifiers: [.shift]
        )

        XCTAssertEqual(result.selectedIDs, ["bravo", "charlie", "delta"])
        XCTAssertEqual(result.primaryID, "delta")
        XCTAssertEqual(result.anchorID, "bravo")
    }

    func testCommandShiftClickAddsRange() {
        let result = LibrarySelectionReducer.select(
            "echo",
            orderedIDs: orderedIDs,
            current: LibrarySelectionResult(
                selectedIDs: ["alpha", "charlie"],
                primaryID: "charlie",
                anchorID: "charlie"
            ),
            modifiers: [.command, .shift]
        )

        XCTAssertEqual(result.selectedIDs, ["alpha", "charlie", "delta", "echo"])
    }

    func testReconcileDropsHiddenItemsAndKeepsStablePrimary() {
        let result = LibrarySelectionReducer.reconcile(
            LibrarySelectionResult(
                selectedIDs: ["alpha", "charlie"],
                primaryID: "charlie",
                anchorID: "alpha"
            ),
            orderedIDs: ["alpha", "bravo"],
            selectsFirstWhenEmpty: true
        )

        XCTAssertEqual(result.selectedIDs, ["alpha"])
        XCTAssertEqual(result.primaryID, "alpha")
        XCTAssertEqual(result.anchorID, "alpha")
    }
}
