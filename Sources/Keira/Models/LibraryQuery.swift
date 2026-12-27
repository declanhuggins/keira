import Foundation

public enum LibrarySortField: String, Codable, CaseIterable, Identifiable, Sendable {
    case title
    case type
    case size
    case contentRating
    case dateAdded
    case dateSubscribed

    public var id: String { rawValue }
}

public enum LibrarySortDirection: String, Codable, CaseIterable, Identifiable, Sendable {
    case ascending
    case descending

    public var id: String { rawValue }
}

public enum LibraryDateAddedRange: String, Codable, CaseIterable, Identifiable, Sendable {
    case today
    case pastWeek
    case pastMonth
    case pastYear

    public var id: String { rawValue }

    fileprivate var interval: TimeInterval {
        switch self {
        case .today: 24 * 60 * 60
        case .pastWeek: 7 * 24 * 60 * 60
        case .pastMonth: 30 * 24 * 60 * 60
        case .pastYear: 365 * 24 * 60 * 60
        }
    }
}

/// Where a wallpaper came from. Source is derived locally and never requires
/// executing wallpaper content or contacting Steam.
public enum LibraryProjectSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case bundled
    case macOS
    case workshop
    case local

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .bundled: "Included with Keira"
        case .macOS: "Included with macOS"
        case .workshop: "Steam Workshop"
        case .local: "My Wallpapers"
        }
    }
}

/// Broad aspect families intentionally mirror Wallpaper Engine's useful
/// browsing groups without claiming dimensions that are not present locally.
public enum LibraryAspectGroup: String, Codable, CaseIterable, Identifiable, Sendable {
    case widescreen
    case ultrawide
    case multiMonitor
    case portrait
    case square
    case other
    case dynamic

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .widescreen: "Widescreen"
        case .ultrawide: "Ultra Widescreen"
        case .multiMonitor: "Multi-Monitor"
        case .portrait: "Portrait / Phone"
        case .square: "Square"
        case .other: "Other Aspect Ratio"
        case .dynamic: "Dynamic / Unknown"
        }
    }

    public var resolutionClasses: [LibraryResolutionClass] {
        LibraryResolutionClass.allCases.filter {
            $0.aspectGroup == self && $0 != .other && $0 != .dynamic
        }
    }
}

public enum LibraryResolutionGroupSelectionState: Equatable, Sendable {
    case off
    case mixed
    case on
}

/// Pixel-size bands based on the wallpaper's actual authored/rendered content,
/// never its Workshop preview thumbnail.
public enum LibraryResolutionClass: String, Codable, CaseIterable, Identifiable, Sendable {
    case standardDefinition
    case hd
    case display1366x768
    case fullHD
    case qhd
    case ultraHD
    case ultrawideStandard
    case ultrawide2560x1080
    case ultrawide3440x1440
    case dualStandard
    case dual3840x1080
    case dual5120x1440
    case dual7680x2160
    case tripleStandard
    case triple4096x768
    case triple5760x1080
    case triple7680x1440
    case triple11520x2160
    case portraitStandard
    case portrait720x1280
    case portrait1080x1920
    case portrait1440x2560
    case portrait2160x3840
    case other
    case dynamic

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .standardDefinition: "Standard Definition"
        case .hd: "HD (1280 × 720)"
        case .display1366x768: "1366 × 768"
        case .fullHD: "Full HD (1920 × 1080)"
        case .qhd: "QHD (2560 × 1440)"
        case .ultraHD: "4K UHD (3840 × 2160)"
        case .ultrawideStandard: "Ultrawide Standard Definition"
        case .ultrawide2560x1080: "2560 × 1080"
        case .ultrawide3440x1440: "3440 × 1440"
        case .dualStandard: "Dual-Monitor Standard Definition"
        case .dual3840x1080: "3840 × 1080"
        case .dual5120x1440: "5120 × 1440"
        case .dual7680x2160: "7680 × 2160"
        case .tripleStandard: "Triple-Monitor Standard Definition"
        case .triple4096x768: "4096 × 768"
        case .triple5760x1080: "5760 × 1080"
        case .triple7680x1440: "7680 × 1440"
        case .triple11520x2160: "11520 × 2160"
        case .portraitStandard: "Portrait Standard Definition"
        case .portrait720x1280: "720 × 1280"
        case .portrait1080x1920: "1080 × 1920"
        case .portrait1440x2560: "1440 × 2560"
        case .portrait2160x3840: "2160 × 3840"
        case .other: "Other Resolution"
        case .dynamic: "Dynamic / Unknown"
        }
    }

    public var family: LibraryResolutionFamily {
        switch self {
        case .standardDefinition, .hd, .display1366x768, .fullHD, .qhd, .ultraHD:
            .widescreen
        case .ultrawideStandard, .ultrawide2560x1080, .ultrawide3440x1440:
            .ultrawide
        case .dualStandard, .dual3840x1080, .dual5120x1440, .dual7680x2160:
            .dualMonitor
        case .tripleStandard, .triple4096x768, .triple5760x1080,
             .triple7680x1440, .triple11520x2160:
            .tripleMonitor
        case .portraitStandard, .portrait720x1280, .portrait1080x1920,
             .portrait1440x2560, .portrait2160x3840:
            .portrait
        case .other, .dynamic:
            .other
        }
    }

    /// Broad aspect bucket used to present exact resolutions and "all of this
    /// shape" choices as one resolution facet.
    public var aspectGroup: LibraryAspectGroup {
        switch self {
        case .standardDefinition, .hd, .display1366x768, .fullHD, .qhd, .ultraHD:
            .widescreen
        case .ultrawideStandard, .ultrawide2560x1080, .ultrawide3440x1440:
            .ultrawide
        case .dualStandard, .dual3840x1080, .dual5120x1440, .dual7680x2160,
             .tripleStandard, .triple4096x768, .triple5760x1080,
             .triple7680x1440, .triple11520x2160:
            .multiMonitor
        case .portraitStandard, .portrait720x1280, .portrait1080x1920,
             .portrait1440x2560, .portrait2160x3840:
            .portrait
        case .other:
            .other
        case .dynamic:
            .dynamic
        }
    }
}

public enum LibraryResolutionFamily: String, CaseIterable, Identifiable, Sendable {
    case widescreen
    case ultrawide
    case dualMonitor
    case tripleMonitor
    case portrait
    case other

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .widescreen: "Widescreen"
        case .ultrawide: "Ultra Widescreen"
        case .dualMonitor: "Dual Monitor"
        case .tripleMonitor: "Triple Monitor"
        case .portrait: "Portrait Monitor / Phone"
        case .other: "Other"
        }
    }
}

/// Extra local metadata used for richer library facets. Dimensions remain nil
/// when the wallpaper is dynamic or its authored resolution cannot be read.
public struct LibraryProjectMetadata: Equatable, Codable, Sendable {
    public let source: LibraryProjectSource
    public let pixelWidth: Int?
    public let pixelHeight: Int?
    public let localAddedAt: Date?
    public let steamUpdatedAt: Date?
    public let steamSubscribedAt: Date?

    public init(
        source: LibraryProjectSource,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        localAddedAt: Date? = nil,
        steamUpdatedAt: Date? = nil,
        steamSubscribedAt: Date? = nil
    ) {
        self.source = source
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.localAddedAt = localAddedAt
        self.steamUpdatedAt = steamUpdatedAt
        self.steamSubscribedAt = steamSubscribedAt
    }

    public var aspectGroup: LibraryAspectGroup {
        guard let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 else {
            return .dynamic
        }

        let ratio = Double(pixelWidth) / Double(pixelHeight)
        switch ratio {
        case 2.65...: return .multiMonitor
        case 2.0...: return .ultrawide
        case 1.2...: return .widescreen
        case 0.9...1.1: return .square
        case ..<0.9: return .portrait
        default: return .other
        }
    }

    public var resolutionClass: LibraryResolutionClass {
        guard let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 else {
            return .dynamic
        }

        switch (pixelWidth, pixelHeight) {
        case (1_280, 720): return .hd
        case (1_366, 768): return .display1366x768
        case (1_920, 1_080): return .fullHD
        case (2_560, 1_440): return .qhd
        case (3_840, 2_160): return .ultraHD
        case (2_560, 1_080): return .ultrawide2560x1080
        case (3_440, 1_440): return .ultrawide3440x1440
        case (3_840, 1_080): return .dual3840x1080
        case (5_120, 1_440): return .dual5120x1440
        case (7_680, 2_160): return .dual7680x2160
        case (4_096, 768): return .triple4096x768
        case (5_760, 1_080): return .triple5760x1080
        case (7_680, 1_440): return .triple7680x1440
        case (11_520, 2_160): return .triple11520x2160
        case (720, 1_280): return .portrait720x1280
        case (1_080, 1_920): return .portrait1080x1920
        case (1_440, 2_560): return .portrait1440x2560
        case (2_160, 3_840): return .portrait2160x3840
        default: break
        }

        let ratio = Double(pixelWidth) / Double(pixelHeight)
        if ratio < 0.9 { return .portraitStandard }
        if ratio >= 4.5 { return .tripleStandard }
        if ratio >= 2.65 { return .dualStandard }
        if ratio >= 2.0 { return .ultrawideStandard }
        if ratio >= 1.2, pixelWidth < 1_280 || pixelHeight < 720 {
            return .standardDefinition
        }
        return .other
    }

    public var dimensionsDescription: String? {
        guard let pixelWidth, let pixelHeight else { return nil }
        return "\(pixelWidth) × \(pixelHeight)"
    }
}

/// Local library facets and ordering independent of any particular view.
///
/// An empty selection means that facet is unrestricted. Multiple values inside
/// one facet use OR semantics; different facet groups use AND semantics. Broad
/// aspect families and exact resolution classes form one combined resolution
/// facet. Filtering is performed before sorting.
public struct LibraryQuery: Equatable, Codable, Sendable {
    /// The filter state shown the first time the library opens. Users can
    /// remove this facet normally with the checkbox or Clear Filters.
    public static var libraryDefault: LibraryQuery {
        LibraryQuery(selectedContentRatings: [.everyone], sortField: .dateSubscribed, sortDirection: .descending)
    }

    public var selectedKinds: Set<WallpaperKind>
    public var excludedKinds: Set<WallpaperKind>
    public var selectedContentRatings: Set<WallpaperContentRating>
    public var excludedContentRatings: Set<WallpaperContentRating>
    public var selectedAspectGroups: Set<LibraryAspectGroup>
    public var excludedAspectGroups: Set<LibraryAspectGroup>
    public var selectedResolutionClasses: Set<LibraryResolutionClass>
    public var excludedResolutionClasses: Set<LibraryResolutionClass>
    public var selectedSources: Set<LibraryProjectSource>
    public var excludedSources: Set<LibraryProjectSource>
    /// Genre choices use OR semantics within the Genre group.
    public var selectedTags: Set<String>
    public var excludedTags: Set<String>
    /// Show Only feature tags are all required, matching Steam's required-tag
    /// behavior rather than being mixed into the Genre OR set.
    public var selectedFeatureTags: Set<String>
    public var excludedFeatureTags: Set<String>
    public var favoritesOnly: Bool
    public var excludeFavorites: Bool
    public var customizableOnly: Bool
    public var excludeCustomizable: Bool
    public var audioResponsiveOnly: Bool
    public var excludeAudioResponsive: Bool
    public var dateAddedRange: LibraryDateAddedRange?
    public var sortField: LibrarySortField
    public var sortDirection: LibrarySortDirection

    public init(
        selectedKinds: Set<WallpaperKind> = [],
        excludedKinds: Set<WallpaperKind> = [],
        selectedContentRatings: Set<WallpaperContentRating> = [],
        excludedContentRatings: Set<WallpaperContentRating> = [],
        selectedAspectGroups: Set<LibraryAspectGroup> = [],
        excludedAspectGroups: Set<LibraryAspectGroup> = [],
        selectedResolutionClasses: Set<LibraryResolutionClass> = [],
        excludedResolutionClasses: Set<LibraryResolutionClass> = [],
        selectedSources: Set<LibraryProjectSource> = [],
        excludedSources: Set<LibraryProjectSource> = [],
        selectedTags: Set<String> = [],
        excludedTags: Set<String> = [],
        selectedFeatureTags: Set<String> = [],
        excludedFeatureTags: Set<String> = [],
        favoritesOnly: Bool = false,
        excludeFavorites: Bool = false,
        customizableOnly: Bool = false,
        excludeCustomizable: Bool = false,
        audioResponsiveOnly: Bool = false,
        excludeAudioResponsive: Bool = false,
        dateAddedRange: LibraryDateAddedRange? = nil,
        sortField: LibrarySortField = .title,
        sortDirection: LibrarySortDirection = .ascending
    ) {
        self.selectedKinds = selectedKinds
        self.excludedKinds = excludedKinds
        self.selectedContentRatings = selectedContentRatings
        self.excludedContentRatings = excludedContentRatings
        self.selectedAspectGroups = selectedAspectGroups
        self.excludedAspectGroups = excludedAspectGroups
        self.selectedResolutionClasses = selectedResolutionClasses
        self.excludedResolutionClasses = excludedResolutionClasses
        self.selectedSources = selectedSources
        self.excludedSources = excludedSources
        self.selectedTags = selectedTags
        self.excludedTags = excludedTags
        self.selectedFeatureTags = selectedFeatureTags
        self.excludedFeatureTags = excludedFeatureTags
        self.favoritesOnly = favoritesOnly
        self.excludeFavorites = excludeFavorites
        self.customizableOnly = customizableOnly
        self.excludeCustomizable = excludeCustomizable
        self.audioResponsiveOnly = audioResponsiveOnly
        self.excludeAudioResponsive = excludeAudioResponsive
        self.dateAddedRange = dateAddedRange
        self.sortField = sortField
        self.sortDirection = sortDirection
    }

    public var hasActiveFacets: Bool {
        !selectedKinds.isEmpty
            || !excludedKinds.isEmpty
            || !selectedContentRatings.isEmpty
            || !excludedContentRatings.isEmpty
            || !selectedAspectGroups.isEmpty
            || !excludedAspectGroups.isEmpty
            || !selectedResolutionClasses.isEmpty
            || !excludedResolutionClasses.isEmpty
            || !selectedSources.isEmpty
            || !excludedSources.isEmpty
            || !selectedTags.isEmpty
            || !excludedTags.isEmpty
            || !selectedFeatureTags.isEmpty
            || !excludedFeatureTags.isEmpty
            || favoritesOnly
            || excludeFavorites
            || customizableOnly
            || excludeCustomizable
            || audioResponsiveOnly
            || excludeAudioResponsive
            || dateAddedRange != nil
    }

    func resolutionFilterState(
        for value: SidebarLibraryResolutionValue
    ) -> SidebarFilterSelectionState {
        switch value {
        case .aspect(let aspect):
            if selectedAspectGroups.contains(aspect) { return .included }
            if excludedAspectGroups.contains(aspect) { return .excluded }
        case .resolution(let resolution):
            if selectedAspectGroups.contains(resolution.aspectGroup)
                || selectedResolutionClasses.contains(resolution) {
                return .included
            }
            if excludedAspectGroups.contains(resolution.aspectGroup)
                || excludedResolutionClasses.contains(resolution) {
                return .excluded
            }
        }
        return .any
    }

    mutating func setResolutionFilterState(
        _ state: SidebarFilterSelectionState,
        for value: SidebarLibraryResolutionValue
    ) {
        switch value {
        case .aspect(let aspect):
            selectedAspectGroups.remove(aspect)
            excludedAspectGroups.remove(aspect)
            switch state {
            case .any: break
            case .included: selectedAspectGroups.insert(aspect)
            case .excluded: excludedAspectGroups.insert(aspect)
            }

        case .resolution(let resolution):
            expandAspectSelection(containing: resolution)
            selectedResolutionClasses.remove(resolution)
            excludedResolutionClasses.remove(resolution)
            switch state {
            case .any: break
            case .included: selectedResolutionClasses.insert(resolution)
            case .excluded: excludedResolutionClasses.insert(resolution)
            }
        }
    }

    private mutating func expandAspectSelection(containing resolution: LibraryResolutionClass) {
        let aspect = resolution.aspectGroup
        let resolutions = Set(aspect.resolutionClasses)
        if selectedAspectGroups.remove(aspect) != nil {
            selectedResolutionClasses.formUnion(resolutions)
        }
        if excludedAspectGroups.remove(aspect) != nil {
            excludedResolutionClasses.formUnion(resolutions)
        }
    }

    public func resolutionGroupSelectionState(
        for aspect: LibraryAspectGroup
    ) -> LibraryResolutionGroupSelectionState {
        if selectedAspectGroups.contains(aspect) { return .on }

        let resolutions = Set(aspect.resolutionClasses)
        let selectedCount = selectedResolutionClasses.intersection(resolutions).count
        guard selectedCount > 0 else { return .off }
        return selectedCount == resolutions.count ? .on : .mixed
    }

    public func isResolutionSelected(_ resolution: LibraryResolutionClass) -> Bool {
        selectedAspectGroups.contains(resolution.aspectGroup)
            || selectedResolutionClasses.contains(resolution)
    }

    public mutating func toggleResolutionGroup(_ aspect: LibraryAspectGroup) {
        let resolutions = Set(aspect.resolutionClasses)
        switch resolutionGroupSelectionState(for: aspect) {
        case .on:
            selectedAspectGroups.remove(aspect)
            selectedResolutionClasses.subtract(resolutions)
        case .off, .mixed:
            selectedAspectGroups.insert(aspect)
            selectedResolutionClasses.subtract(resolutions)
        }
    }

    public mutating func setResolution(
        _ resolution: LibraryResolutionClass,
        isSelected: Bool
    ) {
        let aspect = resolution.aspectGroup
        let resolutions = Set(aspect.resolutionClasses)

        if isSelected {
            guard !selectedAspectGroups.contains(aspect) else { return }
            selectedResolutionClasses.insert(resolution)
            if selectedResolutionClasses.isSuperset(of: resolutions) {
                selectedResolutionClasses.subtract(resolutions)
                selectedAspectGroups.insert(aspect)
            }
            return
        }

        if selectedAspectGroups.remove(aspect) != nil {
            selectedResolutionClasses.formUnion(resolutions)
        }
        selectedResolutionClasses.remove(resolution)
    }

    public func matches(
        _ project: WallpaperProject,
        isFavorite: Bool = false,
        metadata: LibraryProjectMetadata? = nil,
        now: Date = Date()
    ) -> Bool {
        matches(
            project,
            isFavorite: isFavorite,
            metadata: metadata,
            now: now,
            normalizedSelectedTags: Self.normalizedTags(selectedTags),
            normalizedExcludedTags: Self.normalizedTags(excludedTags),
            normalizedSelectedFeatureTags: Self.normalizedTags(selectedFeatureTags),
            normalizedExcludedFeatureTags: Self.normalizedTags(excludedFeatureTags)
        )
    }

    private func matches(
        _ project: WallpaperProject,
        isFavorite: Bool,
        metadata: LibraryProjectMetadata?,
        now: Date,
        normalizedSelectedTags: Set<String>,
        normalizedExcludedTags: Set<String>,
        normalizedSelectedFeatureTags: Set<String>,
        normalizedExcludedFeatureTags: Set<String>
    ) -> Bool {
        if !selectedKinds.isEmpty, !selectedKinds.contains(project.kind) {
            return false
        }
        if excludedKinds.contains(project.kind) { return false }
        if !selectedContentRatings.isEmpty,
           !selectedContentRatings.contains(project.contentRating) {
            return false
        }
        if excludedContentRatings.contains(project.contentRating) { return false }

        let effectiveSource = metadata?.source
            ?? project.sourceHint
            ?? (project.workshopID == nil ? .local : .workshop)
        if !selectedSources.isEmpty, !selectedSources.contains(effectiveSource) {
            return false
        }
        if excludedSources.contains(effectiveSource) { return false }

        let effectiveAspect = metadata?.aspectGroup ?? .dynamic
        let effectiveResolution = metadata?.resolutionClass ?? .dynamic
        let hasResolutionSelection = !selectedAspectGroups.isEmpty
            || !selectedResolutionClasses.isEmpty
        if hasResolutionSelection,
           !selectedAspectGroups.contains(effectiveAspect),
           !selectedResolutionClasses.contains(effectiveResolution) {
            return false
        }
        if excludedAspectGroups.contains(effectiveAspect)
            || excludedResolutionClasses.contains(effectiveResolution) {
            return false
        }

        if !normalizedSelectedTags.isEmpty
            || !normalizedExcludedTags.isEmpty
            || !normalizedSelectedFeatureTags.isEmpty
            || !normalizedExcludedFeatureTags.isEmpty {
            let normalizedProjectTags = Set(project.tags.compactMap(Self.normalizedTag))
            if !normalizedSelectedFeatureTags.isSubset(of: normalizedProjectTags) {
                return false
            }
            if !normalizedExcludedFeatureTags.isDisjoint(with: normalizedProjectTags) {
                return false
            }
            if !normalizedSelectedTags.isEmpty,
               normalizedSelectedTags.isDisjoint(with: normalizedProjectTags) {
                return false
            }
            if !normalizedExcludedTags.isDisjoint(with: normalizedProjectTags) {
                return false
            }
        }

        if favoritesOnly, !isFavorite { return false }
        if excludeFavorites, isFavorite { return false }
        if customizableOnly, !project.hasMeaningfulCustomization { return false }
        if excludeCustomizable, project.hasMeaningfulCustomization { return false }
        if audioResponsiveOnly, !project.supportsAudioResponse { return false }
        if excludeAudioResponsive, project.supportsAudioResponse { return false }
        if let dateAddedRange {
            guard let addedAt = metadata?.localAddedAt,
                  addedAt >= now.addingTimeInterval(-dateAddedRange.interval) else {
                return false
            }
        }
        return true
    }

    public func apply(
        to projects: [WallpaperProject],
        translatedTitles: [String: String] = [:],
        favoriteProjectIDs: Set<String> = [],
        metadataByProjectID: [String: LibraryProjectMetadata] = [:],
        now: Date = Date()
    ) -> [WallpaperProject] {
        let normalizedSelectedTags = Self.normalizedTags(selectedTags)
        let normalizedExcludedTags = Self.normalizedTags(excludedTags)
        let normalizedSelectedFeatureTags = Self.normalizedTags(selectedFeatureTags)
        let normalizedExcludedFeatureTags = Self.normalizedTags(excludedFeatureTags)
        let filtered = projects
            .filter { project in
                matches(
                    project,
                    isFavorite: favoriteProjectIDs.contains(project.id),
                    metadata: metadataByProjectID[project.id],
                    now: now,
                    normalizedSelectedTags: normalizedSelectedTags,
                    normalizedExcludedTags: normalizedExcludedTags,
                    normalizedSelectedFeatureTags: normalizedSelectedFeatureTags,
                    normalizedExcludedFeatureTags: normalizedExcludedFeatureTags
                )
            }
        return sortedForDisplay(filtered, translatedTitles: translatedTitles, metadataByProjectID: metadataByProjectID)
    }

    /// Menu bar collections share the library ordering without inheriting its search or facets.
    func sortedForDisplay(_ projects: [WallpaperProject], translatedTitles: [String: String],
                          metadataByProjectID: [String: LibraryProjectMetadata]) -> [WallpaperProject] {
        projects.sorted { lhs, rhs in
            isOrderedBefore(
                lhs,
                rhs,
                translatedTitles: translatedTitles,
                lhsMetadata: metadataByProjectID[lhs.id],
                rhsMetadata: metadataByProjectID[rhs.id]
            )
        }
    }

    private func isOrderedBefore(
        _ lhs: WallpaperProject,
        _ rhs: WallpaperProject,
        translatedTitles: [String: String],
        lhsMetadata: LibraryProjectMetadata?,
        rhsMetadata: LibraryProjectMetadata?
    ) -> Bool {
        if sortField == .size {
            switch (lhs.fileSize, rhs.fileSize) {
            case (nil, nil):
                return tieBreak(lhs, rhs)
            case (nil, _?):
                return false
            case (_?, nil):
                return true
            case let (left?, right?) where left != right:
                return sortDirection == .ascending ? left < right : left > right
            default:
                return tieBreak(lhs, rhs)
            }
        }

        if sortField == .dateAdded || sortField == .dateSubscribed {
            let leftDate = sortField == .dateAdded
                ? lhsMetadata?.localAddedAt
                : lhsMetadata?.steamSubscribedAt
            let rightDate = sortField == .dateAdded
                ? rhsMetadata?.localAddedAt
                : rhsMetadata?.steamSubscribedAt
            switch (leftDate, rightDate) {
            case (nil, nil): return tieBreak(lhs, rhs)
            case (nil, _?): return false
            case (_?, nil): return true
            case let (left?, right?) where left != right:
                return sortDirection == .ascending ? left < right : left > right
            default: return tieBreak(lhs, rhs)
            }
        }

        let comparison: ComparisonResult = switch sortField {
        case .title:
            lhs.displayTitle(translations: translatedTitles).localizedStandardCompare(rhs.displayTitle(translations: translatedTitles))
        case .type:
            lhs.kind.title.localizedStandardCompare(rhs.kind.title)
        case .size:
            .orderedSame
        case .contentRating:
            lhs.contentRating.title.localizedStandardCompare(rhs.contentRating.title)
        case .dateAdded, .dateSubscribed:
            .orderedSame
        }

        if comparison == .orderedSame {
            return tieBreak(lhs, rhs)
        }
        return sortDirection == .ascending
            ? comparison == .orderedAscending
            : comparison == .orderedDescending
    }

    private func tieBreak(_ lhs: WallpaperProject, _ rhs: WallpaperProject) -> Bool {
        let titleComparison = lhs.title.localizedStandardCompare(rhs.title)
        if titleComparison != .orderedSame {
            return titleComparison == .orderedAscending
        }
        return lhs.id < rhs.id
    }

    private static func normalizedTag(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
    }

    private static func normalizedTags(_ values: Set<String>) -> Set<String> {
        Set(values.compactMap(Self.normalizedTag))
    }
}
