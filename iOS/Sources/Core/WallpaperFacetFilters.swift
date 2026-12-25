import Foundation

public enum WallpaperFacetSelection: String, CaseIterable, Codable, Sendable {
    case any
    case included
    case excluded

    public var title: String {
        switch self {
        case .any: "Any"
        case .included: "Include"
        case .excluded: "Exclude"
        }
    }
}

public enum WallpaperLibrarySource: String, CaseIterable, Codable, Hashable, Sendable {
    case local
    case workshop

    public var title: String { rawValue.capitalized }
}

/// Mobile counterpart to the desktop Library and Discover facets.
///
/// Choices within Type, Rating, Genre, Resolution, and Source use OR semantics.
/// Feature choices are all required, matching the desktop "Show Only" group.
public struct WallpaperFacetFilters: Equatable, Codable, Sendable {
    public var includedKinds: Set<WallpaperKind> = []
    public var excludedKinds: Set<WallpaperKind> = []
    public var includedRatings: Set<WallpaperContentRating> = []
    public var excludedRatings: Set<WallpaperContentRating> = []
    public var includedGenres: Set<String> = []
    public var excludedGenres: Set<String> = []
    public var includedFeatures: Set<String> = []
    public var excludedFeatures: Set<String> = []
    public var includedResolutions: Set<String> = []
    public var excludedResolutions: Set<String> = []
    public var includedSources: Set<WallpaperLibrarySource> = []
    public var excludedSources: Set<WallpaperLibrarySource> = []
    public var favorites: WallpaperFacetSelection = .any
    public var customizable: WallpaperFacetSelection = .any
    public var audioResponsive: WallpaperFacetSelection = .any

    public init() {}

    public var activeCount: Int {
        includedKinds.count + excludedKinds.count
            + includedRatings.count + excludedRatings.count
            + includedGenres.count + excludedGenres.count
            + includedFeatures.count + excludedFeatures.count
            + includedResolutions.count + excludedResolutions.count
            + includedSources.count + excludedSources.count
            + (favorites == .any ? 0 : 1)
            + (customizable == .any ? 0 : 1)
            + (audioResponsive == .any ? 0 : 1)
    }

    public func matches(_ project: WallpaperProject, isFavorite: Bool = false) -> Bool {
        guard matches(value: project.kind, included: includedKinds, excluded: excludedKinds),
              matches(value: project.contentRating, included: includedRatings, excluded: excludedRatings),
              matches(flag: isFavorite, selection: favorites),
              matches(flag: project.supportsAudioResponse, selection: audioResponsive),
              matches(flag: project.hasTag("Customizable"), selection: customizable) else {
            return false
        }
        let source: WallpaperLibrarySource = project.workshopID == nil ? .local : .workshop
        return matches(value: source, included: includedSources, excluded: excludedSources)
            && matchesTags(project.tags)
    }

    public func matches(_ metadata: SteamWorkshopMetadata) -> Bool {
        guard matches(
            value: metadata.inferredKind,
            included: includedKinds,
            excluded: excludedKinds
        ), matches(
            value: metadata.contentRating,
            included: includedRatings,
            excluded: excludedRatings
        ), matches(
            flag: metadata.hasTag("Customizable"),
            selection: customizable
        ), matches(
            flag: metadata.hasTag("Audio responsive"),
            selection: audioResponsive
        ) else {
            return false
        }
        return matchesTags(metadata.tags)
    }

    /// Tags forwarded to Steam's browse endpoint. Client-side matching still
    /// validates every result because the public browse HTML is not a trusted
    /// source of metadata.
    public var requiredWorkshopTags: [String] {
        var tags = includedFeatures
        // These groups use OR semantics in Keira. Steam's required-tag query
        // is only equivalent when a group has one selected value; broader
        // selections are enforced after the bounded metadata response arrives.
        if includedGenres.count == 1 { tags.formUnion(includedGenres) }
        if includedResolutions.count == 1 { tags.formUnion(includedResolutions) }
        if includedKinds.count == 1 { tags.formUnion(includedKinds.map(\.workshopTag)) }
        if includedRatings.count == 1 { tags.formUnion(includedRatings.map(\.workshopTag)) }
        if customizable == .included { tags.insert("Customizable") }
        if audioResponsive == .included { tags.insert("Audio responsive") }
        return tags.sorted()
    }

    public var excludedWorkshopTags: [String] {
        var tags = excludedFeatures.union(excludedGenres).union(excludedResolutions)
        tags.formUnion(excludedKinds.map(\.workshopTag))
        tags.formUnion(excludedRatings.map(\.workshopTag))
        if customizable == .excluded { tags.insert("Customizable") }
        if audioResponsive == .excluded { tags.insert("Audio responsive") }
        return tags.sorted()
    }

    private func matchesTags(_ sourceTags: [String]) -> Bool {
        let tags = Set(sourceTags.map(Self.normalizedTag))
        let requiredFeatures = Set(includedFeatures.map(Self.normalizedTag))
        let rejectedFeatures = Set(excludedFeatures.map(Self.normalizedTag))
        let genres = Set(includedGenres.map(Self.normalizedTag))
        let rejectedGenres = Set(excludedGenres.map(Self.normalizedTag))
        let resolutions = Set(includedResolutions.map(Self.normalizedTag))
        let rejectedResolutions = Set(excludedResolutions.map(Self.normalizedTag))
        return requiredFeatures.isSubset(of: tags)
            && rejectedFeatures.isDisjoint(with: tags)
            && (genres.isEmpty || !genres.isDisjoint(with: tags))
            && rejectedGenres.isDisjoint(with: tags)
            && (resolutions.isEmpty || !resolutions.isDisjoint(with: tags))
            && rejectedResolutions.isDisjoint(with: tags)
    }

    private func matches<Value: Hashable>(
        value: Value,
        included: Set<Value>,
        excluded: Set<Value>
    ) -> Bool {
        (included.isEmpty || included.contains(value)) && !excluded.contains(value)
    }

    private func matches(flag: Bool, selection: WallpaperFacetSelection) -> Bool {
        switch selection {
        case .any: true
        case .included: flag
        case .excluded: !flag
        }
    }

    private static func normalizedTag(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
    }
}

public enum WallpaperFacetTaxonomy {
    public static let features = [
        "Approved", "3D", "Puppet Warp", "HDR", "Media Integration",
        "User Shortcut", "Video Texture", "Asset Pack",
    ]

    public static let genres = [
        "Abstract", "Animal", "Anime", "Cartoon", "CGI", "Cyberpunk", "Fantasy",
        "Game", "Girls", "Guys", "Landscape", "Medieval", "Memes", "MMD", "Music",
        "Nature", "Pixel art", "Relaxing", "Retro", "Sci-Fi", "Sports", "Technology",
        "Television", "Vehicle", "Unspecified",
    ]

    public static let resolutions = [
        "Standard Definition", "1280 x 720", "1366 x 768", "1920 x 1080",
        "2560 x 1440", "3840 x 2160", "Ultrawide Standard Definition",
        "Ultrawide 2560 x 1080", "Ultrawide 3440 x 1440", "Dual Standard Definition",
        "Dual 3840 x 1080", "Triple Standard Definition", "Triple 4096 x 768",
        "Triple 5760 x 1080", "Portrait Standard Definition", "Portrait 720 x 1280",
        "Portrait 1080 x 1920", "Portrait 1440 x 2560", "Portrait 2160 x 3840",
        "Other resolution", "Dynamic resolution",
    ]
}

private extension WallpaperProject {
    func hasTag(_ wanted: String) -> Bool {
        tags.contains { $0.localizedCaseInsensitiveCompare(wanted) == .orderedSame }
    }
}

private extension SteamWorkshopMetadata {
    func hasTag(_ wanted: String) -> Bool {
        tags.contains { $0.localizedCaseInsensitiveCompare(wanted) == .orderedSame }
    }
}

private extension WallpaperKind {
    var workshopTag: String { title }
}

private extension WallpaperContentRating {
    var workshopTag: String { rawValue.capitalized }
}
