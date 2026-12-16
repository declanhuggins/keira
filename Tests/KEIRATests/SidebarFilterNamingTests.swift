import XCTest
@testable import KEIRA

@MainActor
final class SidebarFilterNamingTests: XCTestCase {
    func testLibraryAndDiscoverUseCanonicalWallpaperTypeNames() throws {
        XCTAssertEqual(LibraryFilter.scene.title, "Scene")
        XCTAssertEqual(LibraryFilter.web.title, "Web")
        XCTAssertEqual(LibraryFilter.video.title, "Video")
        XCTAssertEqual(LibraryFilter.image.title, "Image")
        XCTAssertEqual(WallpaperKind.libraryCases.map(\.title), ["Scene", "Video", "Web", "Image"])

        let discoverTypes = SidebarFilterSchema.group(.wallpaperType)
        XCTAssertEqual(discoverTypes.workshopTags, ["Scene", "Video", "Web"])
    }

    func testLibraryAndDiscoverUseCanonicalAgeRatingNames() throws {
        let canonicalRatings = ["Everyone", "Questionable", "Mature"]
        XCTAssertEqual(
            WallpaperContentRating.standardCases.map(\.filterTitle),
            canonicalRatings
        )

        let discoverRatings = SidebarFilterSchema.group(.ageRating)
        XCTAssertEqual(discoverRatings.workshopTags, canonicalRatings)
    }

    func testLibraryAndDiscoverShareCanonicalGroupOrder() {
        XCTAssertEqual(
            SidebarFilterSchema.groups(for: .library).map(\.id),
            [.showOnly, .wallpaperType, .ageRating, .genre, .resolution, .source, .dateAdded]
        )
        XCTAssertEqual(
            SidebarFilterSchema.groups(for: .discover).map(\.id),
            [.showOnly, .wallpaperType, .ageRating, .genre, .resolution]
        )
    }

    func testOneExpansionStateIsSharedAcrossBothFilterSurfaces() {
        let state = SidebarFilterExpansionState()

        XCTAssertTrue(state.isExpanded(.showOnly))
        XCTAssertFalse(state.isExpanded(.wallpaperType))
        XCTAssertFalse(state.isExpanded(.ageRating))
        XCTAssertFalse(state.isExpanded(.genre))

        state.setExpanded(true, for: .genre)
        state.setExpanded(false, for: .showOnly)

        XCTAssertTrue(state.isExpanded(.genre))
        XCTAssertFalse(state.isExpanded(.showOnly))
    }

    func testDiscoverMiscellaneousOptionsBelongToShowOnly() {
        let showOnly = SidebarFilterSchema.group(.showOnly)
        XCTAssertEqual(showOnly.title, "Features")

        XCTAssertEqual(
            Array(showOnly.workshopTags.prefix(3)),
            ["Customizable", "Audio responsive", "Approved"]
        )
        XCTAssertFalse(SidebarFilterSchema.groups(for: .discover).contains { $0.title == "Miscellaneous" })
    }

    func testLibraryAndDiscoverResolutionLabelsComeFromOneCanonicalTaxonomy() {
        let discoverOptions = SidebarFilterSchema.resolutionCategories.flatMap {
            $0.options(for: .discover)
        }

        XCTAssertEqual(
            discoverOptions.first { $0.workshopTag == "1920 x 1080" }?.title,
            LibraryResolutionClass.fullHD.title
        )
        XCTAssertEqual(
            discoverOptions.first { $0.workshopTag == "3840 x 2160" }?.title,
            "4K UHD (3840 × 2160)"
        )
        XCTAssertEqual(
            discoverOptions.first { $0.workshopTag == "Portrait 1080 x 1920" }?.title,
            LibraryResolutionClass.portrait1080x1920.title
        )
        XCTAssertEqual(
            SidebarFilterSchema.resolutionCategories
                .filter { !$0.options(for: .discover).isEmpty }
                .map(\.title),
            [
                "Widescreen", "Ultra Widescreen", "Dual Monitor", "Triple Monitor",
                "Portrait / Phone", "Other", "Dynamic / Unknown",
            ]
        )
    }
}
