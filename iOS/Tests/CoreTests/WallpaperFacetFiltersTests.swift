import Foundation
import Testing
@testable import KEIRACore

struct WallpaperFacetFiltersTests {
    @Test func libraryFacetsMatchDesktopGroupSemantics() throws {
        let workshopID = try WorkshopIdentifier(parsing: "123")
        let project = WallpaperProject(
            id: "123",
            directoryURL: URL(fileURLWithPath: "/tmp/123"),
            title: "Neon Rain",
            kind: .scene,
            workshopID: workshopID,
            contentRating: .everyone,
            tags: ["Cyberpunk", "HDR", "Portrait 1080 x 1920", "Customizable"],
            supportsAudioResponse: true
        )
        var filters = WallpaperFacetFilters()
        filters.includedKinds = [.scene, .video]
        filters.includedGenres = ["Nature", "Cyberpunk"]
        filters.includedFeatures = ["HDR"]
        filters.includedResolutions = ["Portrait 1080 x 1920"]
        filters.includedSources = [.workshop]
        filters.favorites = .included
        filters.customizable = .included
        filters.audioResponsive = .included

        #expect(filters.matches(project, isFavorite: true))
        #expect(!filters.matches(project, isFavorite: false))

        filters.excludedGenres = ["Cyberpunk"]
        #expect(!filters.matches(project, isFavorite: true))
    }

    @Test func discoverFacetsInferTypeAndForwardWorkshopTags() throws {
        let metadata = SteamWorkshopMetadata(
            id: try WorkshopIdentifier(parsing: "456"),
            title: "Portrait City",
            summary: "",
            previewURL: nil,
            consumerAppID: SteamWorkshopClient.wallpaperEngineAppID,
            tags: ["Scene", "Anime", "HDR", "Portrait 1080 x 1920", "Everyone"],
            contentRating: .everyone
        )
        var filters = WallpaperFacetFilters()
        filters.includedKinds = [.scene]
        filters.includedRatings = [.everyone]
        filters.includedGenres = ["Anime"]
        filters.includedFeatures = ["HDR"]
        filters.includedResolutions = ["Portrait 1080 x 1920"]
        filters.excludedFeatures = ["Audio responsive"]

        #expect(filters.matches(metadata))
        #expect(filters.requiredWorkshopTags == [
            "Anime", "Everyone", "HDR", "Portrait 1080 x 1920", "Scene",
        ])
        #expect(filters.excludedWorkshopTags == ["Audio responsive"])

        filters.includedGenres.insert("Nature")
        #expect(!filters.requiredWorkshopTags.contains("Anime"))
        #expect(!filters.requiredWorkshopTags.contains("Nature"))
        #expect(filters.matches(metadata))
    }
}
