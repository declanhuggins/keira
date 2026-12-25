import Foundation
import Testing
@testable import KeiraiOS

struct KeiraVisualMetadataTests {
    @Test func workshopTypeBadgesUseValidatedTags() throws {
        let metadata = SteamWorkshopMetadata(
            id: try WorkshopIdentifier(parsing: "5678"),
            title: "Fixture",
            summary: "",
            previewURL: nil,
            consumerAppID: SteamWorkshopClient.wallpaperEngineAppID,
            tags: ["Everyone", "Scene"],
            contentRating: .everyone
        )

        #expect(metadata.keiraInferredKind == .scene)
        #expect(metadata.keiraInferredKind.keiraSystemImage == "sparkles.rectangle.stack")
    }

    @Test func unknownWorkshopTypesRemainVisiblyUnknown() throws {
        let metadata = SteamWorkshopMetadata(
            id: try WorkshopIdentifier(parsing: "5678"),
            title: "Fixture",
            summary: "",
            previewURL: nil,
            consumerAppID: SteamWorkshopClient.wallpaperEngineAppID,
            tags: ["Everyone", "Abstract"],
            contentRating: .everyone
        )

        #expect(metadata.keiraInferredKind == .unknown)
        #expect(metadata.keiraInferredKind.keiraSystemImage == "rectangle.stack")
    }
}
