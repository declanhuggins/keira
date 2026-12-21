import XCTest
@testable import Keira

final class SelectionPreviewLayoutTests: XCTestCase {
    func testSmallSelectionsShowEveryWallpaper() {
        for count in 0...4 {
            let preview = SelectionPreviewLayout(count: count)
            XCTAssertEqual(preview.tileCount, count)
            XCTAssertEqual(preview.extraCount, 0)
        }
    }

    func testOverflowIncludesWallpaperBehindCount() {
        for count in [5, 8, 1208, 100_000] {
            let preview = SelectionPreviewLayout(count: count)
            XCTAssertEqual(preview.tileCount, 4)
            XCTAssertEqual(preview.extraCount, count - 3)
        }
    }
}
