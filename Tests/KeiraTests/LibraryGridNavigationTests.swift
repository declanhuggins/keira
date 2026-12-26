import AppKit
import XCTest
@testable import Keira

final class LibraryGridNavigationTests: XCTestCase {
    func testHorizontalMovementUsesAdjacentWallpaper() {
        XCTAssertEqual(destination(from: 4, direction: .left), 3)
        XCTAssertEqual(destination(from: 4, direction: .right), 5)
    }

    func testVerticalMovementUsesCurrentColumnCount() {
        XCTAssertEqual(destination(from: 7, direction: .up), 3)
        XCTAssertEqual(destination(from: 3, direction: .down), 7)
    }

    func testDownMovementClampsToClosestWallpaperInPartialLastRow() {
        XCTAssertEqual(
            LibraryGridNavigation.destinationIndex(
                from: 7,
                direction: .down,
                itemCount: 10,
                columnCount: 4
            ),
            9
        )
    }

    func testMovementStopsAtOuterEdges() {
        XCTAssertNil(destination(from: 0, direction: .left))
        XCTAssertNil(destination(from: 0, direction: .up))
        XCTAssertNil(destination(from: 11, direction: .right))
        XCTAssertNil(destination(from: 11, direction: .down))
    }

    func testMissingSelectionStartsAtFirstWallpaper() {
        XCTAssertEqual(
            LibraryGridNavigation.destinationIndex(
                from: nil,
                direction: .right,
                itemCount: 12,
                columnCount: 4
            ),
            0
        )
        XCTAssertNil(
            LibraryGridNavigation.destinationIndex(
                from: nil,
                direction: .right,
                itemCount: 0,
                columnCount: 4
            )
        )
    }

    func testGridKeyboardRoutingHandlesUnmodifiedArrowKeys() {
        XCTAssertEqual(action(keyCode: 123), .move(.left))
        XCTAssertEqual(action(keyCode: 124), .move(.right))
        XCTAssertEqual(action(keyCode: 125), .move(.down))
        XCTAssertEqual(action(keyCode: 126), .move(.up))
    }

    func testGridKeyboardRoutingAppliesOnSpaceWithoutRepeating() {
        XCTAssertEqual(action(keyCode: 49), .apply)
        XCTAssertNil(action(keyCode: 49, isRepeat: true))
    }

    func testGridKeyboardRoutingLeavesModifiedKeysAlone() {
        XCTAssertNil(action(keyCode: 123, modifierFlags: .command))
        XCTAssertNil(action(keyCode: 49, modifierFlags: .shift))
        XCTAssertNil(action(keyCode: 36))
    }

    func testCompactArrowsAllowHardwareFlagsAndKeyRepeat() {
        for repeating in [false, true] {
            for (key, direction) in [(UInt16(123), LibraryGridNavigationDirection.left), (124, .right)] {
                XCTAssertEqual(WallpaperGridKeyboardRouting.action(
                    keyCode: key, modifierFlags: [.function, .numericPad], isRepeat: repeating, scope: .compact
                ), .move(direction))
            }
        }
        for flag: NSEvent.ModifierFlags in [.command, .control, .option, .shift] {
            XCTAssertNil(WallpaperGridKeyboardRouting.action(
                keyCode: 124, modifierFlags: flag, isRepeat: false, scope: .compact
            ))
        }
        for key: UInt16 in [125, 126, 49, 36] {
            XCTAssertNil(WallpaperGridKeyboardRouting.action(
                keyCode: key, modifierFlags: [], isRepeat: false, scope: .compact
            ))
        }
    }

    @MainActor
    func testCompactArrowsLeaveEditingControlsAlone() {
        XCTAssertTrue(WallpaperGridKeyboardRouting.acceptsNavigation(firstResponder: NSScrollView()))
        XCTAssertTrue(WallpaperGridKeyboardRouting.acceptsNavigation(firstResponder: nil))
        XCTAssertFalse(WallpaperGridKeyboardRouting.acceptsNavigation(firstResponder: NSTextView()))
        XCTAssertFalse(WallpaperGridKeyboardRouting.acceptsNavigation(firstResponder: NSTextField()))
        XCTAssertFalse(WallpaperGridKeyboardRouting.acceptsNavigation(firstResponder: NSSlider()))
        XCTAssertFalse(WallpaperGridKeyboardRouting.acceptsNavigation(firstResponder: NSButton()))
        let list = NSCollectionView()
        let child = NSView()
        list.addSubview(child)
        XCTAssertFalse(WallpaperGridKeyboardRouting.acceptsNavigation(firstResponder: child))
        child.removeFromSuperview()
        XCTAssertTrue(WallpaperGridKeyboardRouting.acceptsNavigation(firstResponder: child))
    }

    private func destination(
        from index: Int,
        direction: LibraryGridNavigationDirection
    ) -> Int? {
        LibraryGridNavigation.destinationIndex(
            from: index,
            direction: direction,
            itemCount: 12,
            columnCount: 4
        )
    }

    private func action(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags = [],
        isRepeat: Bool = false
    ) -> WallpaperGridKeyboardAction? {
        WallpaperGridKeyboardRouting.action(
            keyCode: keyCode,
            modifierFlags: modifierFlags,
            isRepeat: isRepeat
        )
    }
}
