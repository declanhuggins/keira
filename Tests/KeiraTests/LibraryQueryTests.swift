import Foundation
import XCTest
@testable import Keira

final class LibraryQueryTests: XCTestCase {
    func testLibraryDefaultStartsWithAllAgesSelected() {
        let query = LibraryQuery.libraryDefault

        XCTAssertEqual(query.selectedContentRatings, [.everyone])
        XCTAssertTrue(query.hasActiveFacets)
    }

    func testLibraryStartsWithNewestSubscriptionsThenUndatedWallpapers() {
        let projects = [makeProject(id: "a", title: "Alpha"), makeProject(id: "b", title: "Beta"),
                        makeProject(id: "z", title: "Zulu")]
        let metadata = [
            "b": LibraryProjectMetadata(source: .workshop, steamSubscribedAt: Date(timeIntervalSince1970: 1)),
            "z": LibraryProjectMetadata(source: .workshop, steamSubscribedAt: Date(timeIntervalSince1970: 2)),
        ]
        let sorted = LibraryQuery.libraryDefault.sortedForDisplay(projects, translatedTitles: [:], metadataByProjectID: metadata)
        XCTAssertEqual(sorted.map(\.id), ["z", "b", "a"])
    }

    func testDefaultQueryKeepsEveryProjectAndSortsByTitle() {
        let projects = [
            makeProject(id: "z", title: "Zulu"),
            makeProject(id: "b", title: "bravo"),
            makeProject(id: "a", title: "Alpha"),
        ]

        let query = LibraryQuery()

        XCTAssertFalse(query.hasActiveFacets)
        XCTAssertEqual(query.apply(to: projects).map(\.id), ["a", "b", "z"])
    }

    func testMenuOrderingSharesLibrarySortWithoutApplyingLibraryFilters() {
        let projects = [makeProject(id: "a", title: "Alpha"), makeProject(id: "b", title: "Beta")]
        var query = LibraryQuery(favoritesOnly: true, sortDirection: .descending)
        XCTAssertTrue(query.apply(to: projects).isEmpty)
        XCTAssertEqual(query.sortedForDisplay(projects, translatedTitles: [:], metadataByProjectID: [:]).map(\.id),
                       ["b", "a"])
        let metadata = ["a": LibraryProjectMetadata(source: .workshop, steamSubscribedAt: .now)]
        query.sortField = .dateSubscribed
        XCTAssertEqual(query.sortedForDisplay(projects, translatedTitles: [:], metadataByProjectID: metadata).map(\.id),
                       ["a", "b"])
    }

    func testFacetValuesUseORWhileDifferentFacetsUseAND() throws {
        try withTemporaryDirectory { directory in
            let entryURL = directory.appendingPathComponent("valid.png")
            try writeUTF8("image", to: entryURL)
            let property = WallpaperProperty(id: "speed", title: "Speed", kind: .slider)
            let projects = [
                makeProject(
                    id: "everyone-anime",
                    title: "Everyone Anime",
                    kind: .image,
                    entryURL: entryURL,
                    rating: .everyone,
                    tags: ["Animé"],
                    properties: [property],
                    supportsAudioResponse: true
                ),
                makeProject(
                    id: "mature-landscape",
                    title: "Mature Landscape",
                    kind: .image,
                    entryURL: entryURL,
                    rating: .mature,
                    tags: ["Landscape"],
                    properties: [property],
                    supportsAudioResponse: true
                ),
                makeProject(
                    id: "questionable-anime",
                    title: "Questionable Anime",
                    kind: .image,
                    entryURL: entryURL,
                    rating: .questionable,
                    tags: ["Anime"],
                    properties: [property],
                    supportsAudioResponse: true
                ),
                makeProject(
                    id: "not-customizable",
                    title: "Not Customizable",
                    kind: .image,
                    entryURL: entryURL,
                    rating: .everyone,
                    tags: ["Anime"],
                    supportsAudioResponse: true
                ),
                makeProject(
                    id: "not-audio-responsive",
                    title: "Not Audio Responsive",
                    kind: .image,
                    entryURL: entryURL,
                    rating: .everyone,
                    tags: ["Anime"],
                    properties: [property]
                ),
            ]
            let query = LibraryQuery(
                selectedContentRatings: [.everyone, .mature],
                selectedTags: ["anime", "landscape"],
                customizableOnly: true,
                audioResponsiveOnly: true
            )

            XCTAssertTrue(query.hasActiveFacets)
            XCTAssertEqual(
                query.apply(to: projects).map(\.id),
                ["everyone-anime", "mature-landscape"]
            )
        }
    }

    func testShowOnlyFeatureTagsUseANDWhileGenreUsesItsOwnORFacet() {
        let projects = [
            makeProject(id: "anime-all", title: "Anime All", tags: ["Anime", "HDR", "3D"]),
            makeProject(id: "anime-hdr", title: "Anime HDR", tags: ["Anime", "HDR"]),
            makeProject(
                id: "landscape-all",
                title: "Landscape All",
                tags: ["Landscape", "HDR", "3D"]
            ),
        ]
        let query = LibraryQuery(
            selectedTags: ["Anime"],
            selectedFeatureTags: ["HDR", "3D"]
        )

        XCTAssertEqual(query.apply(to: projects).map(\.id), ["anime-all"])
    }

    func testExcludedLibraryFacetsRejectMatchingWallpapersAcrossGroups() {
        let animeScene = makeProject(
            id: "anime-scene",
            title: "Anime Scene",
            kind: .scene,
            rating: .everyone,
            tags: ["Anime", "HDR"],
            supportsAudioResponse: true
        )
        let landscapeVideo = makeProject(
            id: "landscape-video",
            title: "Landscape Video",
            kind: .video,
            rating: .questionable,
            tags: ["Landscape"]
        )

        XCTAssertEqual(
            LibraryQuery(excludedKinds: [.scene]).apply(to: [animeScene, landscapeVideo]).map(\.id),
            [landscapeVideo.id]
        )
        XCTAssertEqual(
            LibraryQuery(excludedContentRatings: [.questionable])
                .apply(to: [animeScene, landscapeVideo]).map(\.id),
            [animeScene.id]
        )
        XCTAssertEqual(
            LibraryQuery(excludedTags: ["animé"])
                .apply(to: [animeScene, landscapeVideo]).map(\.id),
            [landscapeVideo.id]
        )
        XCTAssertEqual(
            LibraryQuery(excludedFeatureTags: ["HDR"])
                .apply(to: [animeScene, landscapeVideo]).map(\.id),
            [landscapeVideo.id]
        )
        XCTAssertEqual(
            LibraryQuery(excludeAudioResponsive: true)
                .apply(to: [animeScene, landscapeVideo]).map(\.id),
            [landscapeVideo.id]
        )
    }

    func testIncludedAndExcludedValuesComposeWithoutLosingORFacetSemantics() {
        let anime = makeProject(id: "anime", title: "Anime", tags: ["Anime"])
        let landscape = makeProject(id: "landscape", title: "Landscape", tags: ["Landscape"])
        let both = makeProject(id: "both", title: "Both", tags: ["Anime", "Landscape"])

        let query = LibraryQuery(selectedTags: ["Anime"], excludedTags: ["Landscape"])

        XCTAssertEqual(query.apply(to: [anime, landscape, both]).map(\.id), [anime.id])
    }

    func testCustomizableFacetIgnoresSoleWallpaperEngineSchemeColor() {
        let schemeColor = WallpaperProperty(
            id: "schemecolor",
            title: "ui_browse_properties_scheme_color",
            kind: .color
        )
        let speed = WallpaperProperty(id: "speed", title: "Speed", kind: .slider)
        let projects = [
            makeProject(id: "none", title: "No Properties"),
            makeProject(id: "scheme", title: "Scheme Only", properties: [schemeColor]),
            makeProject(id: "speed", title: "Speed", properties: [speed]),
            makeProject(
                id: "both",
                title: "Scheme and Speed",
                properties: [schemeColor, speed]
            ),
        ]

        XCTAssertEqual(
            LibraryQuery(customizableOnly: true).apply(to: projects).map(\.id),
            ["both", "speed"]
        )
    }

    func testTypeSortSupportsBothDirectionsWithStableTitleTieBreaks() {
        let projects = [
            makeProject(id: "video-z", title: "Zulu", kind: .video),
            makeProject(id: "image", title: "Image", kind: .image),
            makeProject(id: "scene-z", title: "Zulu", kind: .scene),
            makeProject(id: "scene-a", title: "Alpha", kind: .scene),
        ]

        XCTAssertEqual(
            LibraryQuery(sortField: .type).apply(to: projects).map(\.id),
            ["image", "scene-a", "scene-z", "video-z"]
        )
        XCTAssertEqual(
            LibraryQuery(sortField: .type, sortDirection: .descending)
                .apply(to: projects).map(\.id),
            ["video-z", "scene-a", "scene-z", "image"]
        )
    }

    func testSizeSortKeepsUnknownSizesLastInBothDirections() {
        let projects = [
            makeProject(id: "unknown", title: "Unknown", fileSize: nil),
            makeProject(id: "large", title: "Large", fileSize: 200),
            makeProject(id: "small", title: "Small", fileSize: 10),
        ]

        XCTAssertEqual(
            LibraryQuery(sortField: .size).apply(to: projects).map(\.id),
            ["small", "large", "unknown"]
        )
        XCTAssertEqual(
            LibraryQuery(sortField: .size, sortDirection: .descending)
                .apply(to: projects).map(\.id),
            ["large", "small", "unknown"]
        )
    }

    func testTypeSourceResolutionAndFavoritesFacetsCompose() {
        let localFavorite = makeProject(
            id: "local-favorite",
            title: "Local Favorite",
            kind: .image
        )
        let workshopFavorite = makeProject(
            id: "workshop-favorite",
            title: "Workshop Favorite",
            kind: .scene,
            workshopID: "42"
        )
        let localVideo = makeProject(
            id: "local-video",
            title: "Local Video",
            kind: .video
        )
        let projects = [localFavorite, workshopFavorite, localVideo]
        let metadata = [
            localFavorite.id: LibraryProjectMetadata(
                source: .local,
                pixelWidth: 1_920,
                pixelHeight: 1_080
            ),
            workshopFavorite.id: LibraryProjectMetadata(
                source: .workshop,
                pixelWidth: 3_440,
                pixelHeight: 1_440
            ),
            localVideo.id: LibraryProjectMetadata(source: .local),
        ]
        let query = LibraryQuery(
            selectedKinds: [.image, .scene],
            selectedAspectGroups: [.widescreen, .ultrawide],
            selectedResolutionClasses: [.fullHD, .ultrawide3440x1440],
            selectedSources: [.workshop],
            favoritesOnly: true
        )

        XCTAssertEqual(
            query.apply(
                to: projects,
                favoriteProjectIDs: [localFavorite.id, workshopFavorite.id],
                metadataByProjectID: metadata
            ).map(\.id),
            [workshopFavorite.id]
        )
    }

    func testDimensionFacetsClassifyKnownAndUnknownMetadataHonestly() {
        XCTAssertEqual(
            LibraryProjectMetadata(source: .local, pixelWidth: 5_760, pixelHeight: 1_080).aspectGroup,
            .multiMonitor
        )
        XCTAssertEqual(
            LibraryProjectMetadata(source: .local, pixelWidth: 1_080, pixelHeight: 1_920).aspectGroup,
            .portrait
        )
        XCTAssertEqual(
            LibraryProjectMetadata(source: .local, pixelWidth: 3_840, pixelHeight: 2_160).resolutionClass,
            .ultraHD
        )
        XCTAssertEqual(
            LibraryProjectMetadata(source: .local, pixelWidth: 3_440, pixelHeight: 1_440).resolutionClass,
            .ultrawide3440x1440
        )
        XCTAssertEqual(
            LibraryProjectMetadata(source: .local, pixelWidth: 5_760, pixelHeight: 1_080).resolutionClass,
            .triple5760x1080
        )
        XCTAssertEqual(LibraryResolutionClass.fullHD.aspectGroup, .widescreen)
        XCTAssertEqual(LibraryResolutionClass.ultrawide3440x1440.aspectGroup, .ultrawide)
        XCTAssertEqual(LibraryResolutionClass.triple5760x1080.aspectGroup, .multiMonitor)
        XCTAssertEqual(LibraryResolutionClass.portrait1080x1920.aspectGroup, .portrait)
        XCTAssertEqual(LibraryProjectMetadata(source: .local).aspectGroup, .dynamic)
        XCTAssertEqual(LibraryProjectMetadata(source: .local).resolutionClass, .dynamic)
    }

    func testBroadAspectAndExactResolutionChoicesShareOneORFacet() {
        let fullHD = makeProject(id: "full-hd", title: "Full HD")
        let ultrawide = makeProject(id: "ultrawide", title: "Ultrawide")
        let portrait = makeProject(id: "portrait", title: "Portrait")
        let metadata = [
            fullHD.id: LibraryProjectMetadata(
                source: .local,
                pixelWidth: 1_920,
                pixelHeight: 1_080
            ),
            ultrawide.id: LibraryProjectMetadata(
                source: .local,
                pixelWidth: 3_440,
                pixelHeight: 1_440
            ),
            portrait.id: LibraryProjectMetadata(
                source: .local,
                pixelWidth: 1_080,
                pixelHeight: 1_920
            ),
        ]
        let query = LibraryQuery(
            selectedAspectGroups: [.ultrawide],
            selectedResolutionClasses: [.fullHD]
        )

        XCTAssertEqual(
            query.apply(
                to: [portrait, ultrawide, fullHD],
                metadataByProjectID: metadata
            ).map(\.id),
            [fullHD.id, ultrawide.id]
        )
    }

    func testResolutionGroupToggleSelectsAndClearsEveryChild() {
        var query = LibraryQuery()
        let widescreenResolutions = Set(LibraryAspectGroup.widescreen.resolutionClasses)
        XCTAssertFalse(widescreenResolutions.isEmpty)

        query.toggleResolutionGroup(.widescreen)

        XCTAssertEqual(query.resolutionGroupSelectionState(for: .widescreen), .on)
        XCTAssertTrue(widescreenResolutions.allSatisfy(query.isResolutionSelected))

        query.toggleResolutionGroup(.widescreen)

        XCTAssertEqual(query.resolutionGroupSelectionState(for: .widescreen), .off)
        XCTAssertTrue(widescreenResolutions.allSatisfy { !query.isResolutionSelected($0) })
    }

    func testClearingOneChildTurnsCheckedResolutionGroupMixed() {
        var query = LibraryQuery()
        let widescreenResolutions = Set(LibraryAspectGroup.widescreen.resolutionClasses)
        query.toggleResolutionGroup(.widescreen)

        query.setResolution(.hd, isSelected: false)

        XCTAssertEqual(query.resolutionGroupSelectionState(for: .widescreen), .mixed)
        XCTAssertFalse(query.isResolutionSelected(.hd))
        XCTAssertTrue(
            widescreenResolutions.subtracting([.hd]).allSatisfy(query.isResolutionSelected)
        )

        query.setResolution(.hd, isSelected: true)

        XCTAssertEqual(query.resolutionGroupSelectionState(for: .widescreen), .on)
        XCTAssertTrue(widescreenResolutions.allSatisfy(query.isResolutionSelected))
    }

    func testOtherAspectAndDynamicAreLeafGroupsWithoutCatchAllResolutionChildren() {
        XCTAssertTrue(LibraryAspectGroup.other.resolutionClasses.isEmpty)
        XCTAssertTrue(LibraryAspectGroup.dynamic.resolutionClasses.isEmpty)

        let otherAspect = makeProject(id: "other-aspect", title: "Other Aspect")
        let nonstandardWidescreen = makeProject(
            id: "nonstandard-widescreen",
            title: "Nonstandard Widescreen"
        )
        let metadata = [
            otherAspect.id: LibraryProjectMetadata(
                source: .local,
                pixelWidth: 1_150,
                pixelHeight: 1_000
            ),
            nonstandardWidescreen.id: LibraryProjectMetadata(
                source: .local,
                pixelWidth: 1_600,
                pixelHeight: 900
            ),
        ]

        XCTAssertEqual(metadata[otherAspect.id]?.resolutionClass, .other)
        XCTAssertEqual(metadata[nonstandardWidescreen.id]?.resolutionClass, .other)
        XCTAssertEqual(
            LibraryQuery(selectedAspectGroups: [.other]).apply(
                to: [nonstandardWidescreen, otherAspect],
                metadataByProjectID: metadata
            ).map(\.id),
            [otherAspect.id]
        )
    }

    func testResolutionIncludeExcludeStatesAndCategoryAggregateRemainUnambiguous() {
        var query = LibraryQuery()
        let widescreen = SidebarFilterSchema.resolutionCategories.first { $0.id == "widescreen" }!
        let values = widescreen.options(for: .library).compactMap(\.libraryValue)

        for value in values {
            query.setResolutionFilterState(.included, for: value)
        }
        XCTAssertEqual(
            SidebarFilterAggregateState(values.map { query.resolutionFilterState(for: $0) }),
            .included
        )

        query.setResolutionFilterState(.excluded, for: .resolution(.hd))
        XCTAssertEqual(query.resolutionFilterState(for: .resolution(.hd)), .excluded)
        XCTAssertEqual(
            SidebarFilterAggregateState(values.map { query.resolutionFilterState(for: $0) }),
            .mixed
        )

        let hd = makeProject(id: "hd", title: "HD")
        let fullHD = makeProject(id: "full-hd", title: "Full HD")
        let metadata = [
            hd.id: LibraryProjectMetadata(source: .local, pixelWidth: 1_280, pixelHeight: 720),
            fullHD.id: LibraryProjectMetadata(source: .local, pixelWidth: 1_920, pixelHeight: 1_080),
        ]
        XCTAssertEqual(
            query.apply(to: [hd, fullHD], metadataByProjectID: metadata).map(\.id),
            [fullHD.id]
        )
    }

    func testDateAddedFacetAndDateSortUseMetadataWithUnknownDatesLast() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let recent = makeProject(id: "recent", title: "Recent")
        let old = makeProject(id: "old", title: "Old")
        let unknown = makeProject(id: "unknown-date", title: "Unknown")
        let metadata = [
            recent.id: LibraryProjectMetadata(
                source: .local,
                localAddedAt: now.addingTimeInterval(-2 * 24 * 60 * 60),
                steamUpdatedAt: now.addingTimeInterval(-20),
                steamSubscribedAt: now.addingTimeInterval(-10)
            ),
            old.id: LibraryProjectMetadata(
                source: .workshop,
                localAddedAt: now.addingTimeInterval(-90 * 24 * 60 * 60),
                steamUpdatedAt: now.addingTimeInterval(-10),
                steamSubscribedAt: now.addingTimeInterval(-20)
            ),
            unknown.id: LibraryProjectMetadata(source: .local),
        ]

        let filtered = LibraryQuery(
            dateAddedRange: .pastWeek,
            sortField: .dateAdded,
            sortDirection: .descending
        ).apply(
            to: [old, unknown, recent],
            metadataByProjectID: metadata,
            now: now
        )
        XCTAssertEqual(filtered.map(\.id), [recent.id])

        let subscriptionSorted = LibraryQuery(
            sortField: .dateSubscribed,
            sortDirection: .descending
        ).apply(
            to: [recent, unknown, old],
            metadataByProjectID: metadata,
            now: now
        )
        XCTAssertEqual(subscriptionSorted.map(\.id), [recent.id, old.id, unknown.id])
    }

    private func makeProject(
        id: String,
        title: String,
        kind: WallpaperKind = .image,
        entryURL: URL? = nil,
        fileSize: Int64? = nil,
        rating: WallpaperContentRating = .mature,
        tags: [String] = [],
        properties: [WallpaperProperty] = [],
        supportsAudioResponse: Bool = false,
        workshopID: String? = nil
    ) -> WallpaperProject {
        WallpaperProject(
            id: id,
            directoryURL: URL(fileURLWithPath: "/tmp/KeiraQueryTests/\(id)", isDirectory: true),
            title: title,
            kind: kind,
            entryURL: entryURL,
            workshopID: workshopID,
            properties: properties,
            fileSize: fileSize,
            contentRating: rating,
            tags: tags,
            supportsAudioResponse: supportsAudioResponse
        )
    }
}
