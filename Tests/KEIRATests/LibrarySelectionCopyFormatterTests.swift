import Foundation
import XCTest
@testable import KEIRA

final class LibrarySelectionCopyFormatterTests: XCTestCase {
    func testIdentifiersPreserveVisibleSelectionOrder() {
        XCTAssertEqual(
            LibrarySelectionCopyFormatter.identifiers(for: ["third", "first", "second"]),
            "third\nfirst\nsecond"
        )
    }

    func testFilePathsFollowRequestedIDOrderRatherThanProjectStorageOrder() {
        let projects = [
            makeProject(id: "first", path: "/Wallpapers/First"),
            makeProject(id: "second", path: "/Wallpapers/Second"),
            makeProject(id: "third", path: "/Wallpapers/Third"),
        ]

        XCTAssertEqual(
            LibrarySelectionCopyFormatter.filePaths(
                for: ["third", "first", "second"],
                projects: projects
            ),
            "/Wallpapers/Third\n/Wallpapers/First\n/Wallpapers/Second"
        )
    }

    func testFilePathsSafelySkipAProjectThatIsNoLongerAvailable() {
        XCTAssertEqual(
            LibrarySelectionCopyFormatter.filePaths(
                for: ["missing", "present"],
                projects: [makeProject(id: "present", path: "/Wallpapers/Present")]
            ),
            "/Wallpapers/Present"
        )
    }

    private func makeProject(id: String, path: String) -> WallpaperProject {
        WallpaperProject(
            id: id,
            directoryURL: URL(fileURLWithPath: path, isDirectory: true),
            title: id,
            kind: .scene
        )
    }
}
