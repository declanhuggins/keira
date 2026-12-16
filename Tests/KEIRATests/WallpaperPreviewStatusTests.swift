import XCTest
@testable import KEIRA

final class WallpaperPreviewStatusTests: XCTestCase {
    func testLifecycleStateMapsToRendererStatus() {
        XCTAssertEqual(
            WallpaperPreviewStatus.resolve(
                projectID: "one",
                lifecycle: .loading(projectID: "one")
            ),
            .loading
        )
        XCTAssertEqual(
            WallpaperPreviewStatus.resolve(
                projectID: "one",
                lifecycle: .active(projectID: "one")
            ),
            .active
        )
        XCTAssertEqual(
            WallpaperPreviewStatus.resolve(
                projectID: "one",
                lifecycle: .failed(projectID: "one", message: "Could not publish")
            ),
            .failed("Could not publish")
        )
    }

    func testSelectionAloneNeverCreatesATextBadge() {
        XCTAssertNil(
            WallpaperPreviewStatus.resolve(
                projectID: "selected",
                lifecycle: .active(projectID: "other")
            )
        )
    }

    func testIdleProjectHasNoBadge() {
        XCTAssertNil(
            WallpaperPreviewStatus.resolve(
                projectID: "one",
                lifecycle: .idle
            )
        )
    }
}
