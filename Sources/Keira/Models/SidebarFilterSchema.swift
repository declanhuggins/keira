import Foundation
import Observation

enum SidebarFilterScope: Hashable, Sendable {
    case library
    case discover
}

/// The semantic state shared by Library and Discover filter rows. Discover
/// serializes this as Steam required/excluded tags; Library evaluates it
/// directly against installed wallpaper metadata.
enum SidebarFilterSelectionState: String, CaseIterable, Identifiable, Sendable {
    case any
    case included
    case excluded

    var id: String { rawValue }

    var title: String {
        switch self {
        case .any: "Any"
        case .included: "Include"
        case .excluded: "Exclude"
        }
    }

    var systemImage: String {
        switch self {
        case .any: "circle"
        case .included: "checkmark.circle.fill"
        case .excluded: "minus.circle.fill"
        }
    }

    var next: SidebarFilterSelectionState {
        switch self {
        case .any: .included
        case .included: .excluded
        case .excluded: .any
        }
    }
}

/// Category summaries need a fourth state because a category can contain a
/// mixture of included, excluded, and unrestricted children. Category menus
/// expose explicit actions rather than overloading the checkbox mixed state.
enum SidebarFilterAggregateState: Equatable, Sendable {
    case any
    case included
    case excluded
    case mixed

    init<S: Sequence>(_ states: S) where S.Element == SidebarFilterSelectionState {
        let values = Set(states)
        switch values {
        case []: self = .any
        case [.any]: self = .any
        case [.included]: self = .included
        case [.excluded]: self = .excluded
        default: self = .mixed
        }
    }

    var title: String {
        switch self {
        case .any: "Any"
        case .included: "Included"
        case .excluded: "Excluded"
        case .mixed: "Mixed"
        }
    }

    var systemImage: String {
        switch self {
        case .any: "circle"
        case .included: "checkmark.circle.fill"
        case .excluded: "minus.circle.fill"
        case .mixed: "ellipsis.circle.fill"
        }
    }
}

enum SidebarLibraryResolutionValue: Hashable, Sendable {
    case aspect(LibraryAspectGroup)
    case resolution(LibraryResolutionClass)
}

struct SidebarResolutionOption: Identifiable, Sendable {
    let id: String
    let title: String
    let workshopTag: String?
    let libraryValue: SidebarLibraryResolutionValue?

    init(
        id: String,
        title: String,
        workshopTag: String? = nil,
        libraryValue: SidebarLibraryResolutionValue? = nil
    ) {
        self.id = id
        self.title = title
        self.workshopTag = workshopTag
        self.libraryValue = libraryValue
    }

    func isVisible(in scope: SidebarFilterScope) -> Bool {
        switch scope {
        case .library: libraryValue != nil
        case .discover: workshopTag != nil
        }
    }
}

struct SidebarResolutionCategory: Identifiable, Sendable {
    let id: String
    let title: String
    let options: [SidebarResolutionOption]

    func options(for scope: SidebarFilterScope) -> [SidebarResolutionOption] {
        options.filter { $0.isVisible(in: scope) }
    }
}

enum SidebarFilterGroupID: String, CaseIterable, Identifiable, Sendable {
    case showOnly
    case wallpaperType
    case ageRating
    case genre
    case resolution
    case source
    case dateAdded

    var id: String { rawValue }
}

/// One canonical filter taxonomy shared by the installed Library and Steam
/// Discover. Each surface adapts these definitions to its data source: Library
/// evaluates local project metadata, while Discover converts the same choices
/// into Workshop required/excluded tags.
struct SidebarFilterGroupDefinition: Identifiable, Sendable {
    let id: SidebarFilterGroupID
    let title: String
    let systemImage: String
    let scopes: Set<SidebarFilterScope>
    let workshopTags: [String]

    func isVisible(in scope: SidebarFilterScope) -> Bool {
        scopes.contains(scope)
    }
}

enum SidebarFilterSchema {
    /// Canonical resolution taxonomy for both surfaces. Human-facing titles
    /// intentionally differ from Steam's API tag spelling (for example `x`
    /// versus the typographic multiplication sign).
    static let resolutionCategories: [SidebarResolutionCategory] = [
        SidebarResolutionCategory(
            id: "widescreen",
            title: "Widescreen",
            options: [
                resolutionOption(.standardDefinition, workshopTag: "Standard Definition"),
                resolutionOption(.hd, workshopTag: "1280 x 720"),
                resolutionOption(.display1366x768, workshopTag: "1366 x 768"),
                resolutionOption(.fullHD, workshopTag: "1920 x 1080"),
                resolutionOption(.qhd, workshopTag: "2560 x 1440"),
                resolutionOption(.ultraHD, workshopTag: "3840 x 2160"),
            ]
        ),
        SidebarResolutionCategory(
            id: "ultrawide",
            title: "Ultra Widescreen",
            options: [
                resolutionOption(
                    .ultrawideStandard,
                    workshopTag: "Ultrawide Standard Definition"
                ),
                resolutionOption(.ultrawide2560x1080, workshopTag: "Ultrawide 2560 x 1080"),
                resolutionOption(.ultrawide3440x1440, workshopTag: "Ultrawide 3440 x 1440"),
            ]
        ),
        SidebarResolutionCategory(
            id: "dual-monitor",
            title: "Dual Monitor",
            options: [
                resolutionOption(.dualStandard, workshopTag: "Dual Standard Definition"),
                resolutionOption(.dual3840x1080, workshopTag: "Dual 3840 x 1080"),
                resolutionOption(.dual5120x1440),
                resolutionOption(.dual7680x2160),
            ]
        ),
        SidebarResolutionCategory(
            id: "triple-monitor",
            title: "Triple Monitor",
            options: [
                resolutionOption(.tripleStandard, workshopTag: "Triple Standard Definition"),
                resolutionOption(.triple4096x768, workshopTag: "Triple 4096 x 768"),
                resolutionOption(.triple5760x1080, workshopTag: "Triple 5760 x 1080"),
                resolutionOption(.triple7680x1440),
                resolutionOption(.triple11520x2160),
            ]
        ),
        SidebarResolutionCategory(
            id: "portrait",
            title: "Portrait / Phone",
            options: [
                resolutionOption(
                    .portraitStandard,
                    workshopTag: "Portrait Standard Definition"
                ),
                resolutionOption(.portrait720x1280, workshopTag: "Portrait 720 x 1280"),
                resolutionOption(.portrait1080x1920, workshopTag: "Portrait 1080 x 1920"),
                resolutionOption(.portrait1440x2560, workshopTag: "Portrait 1440 x 2560"),
                resolutionOption(.portrait2160x3840, workshopTag: "Portrait 2160 x 3840"),
            ]
        ),
        SidebarResolutionCategory(
            id: "square",
            title: "Square",
            options: [
                SidebarResolutionOption(
                    id: "square",
                    title: "Square",
                    libraryValue: .aspect(.square)
                ),
            ]
        ),
        SidebarResolutionCategory(
            id: "other",
            title: "Other",
            options: [
                resolutionOption(.other, workshopTag: "Other resolution"),
            ]
        ),
        SidebarResolutionCategory(
            id: "dynamic",
            title: "Dynamic / Unknown",
            options: [
                resolutionOption(.dynamic, workshopTag: "Dynamic resolution"),
            ]
        ),
    ]

    private static func resolutionOption(
        _ resolution: LibraryResolutionClass,
        workshopTag: String? = nil
    ) -> SidebarResolutionOption {
        SidebarResolutionOption(
            id: resolution.id,
            title: resolution.title,
            workshopTag: workshopTag,
            libraryValue: .resolution(resolution)
        )
    }

    static var resolutionWorkshopTags: [String] {
        resolutionCategories.flatMap(\.options).compactMap(\.workshopTag)
    }

    static let groups: [SidebarFilterGroupDefinition] = [
        SidebarFilterGroupDefinition(
            id: .showOnly,
            title: "Features",
            systemImage: "checklist",
            scopes: [.library, .discover],
            workshopTags: [
                "Customizable", "Audio responsive", "Approved", "3D", "Puppet Warp",
                "HDR", "Media Integration", "User Shortcut", "Video Texture", "Asset Pack",
            ]
        ),
        SidebarFilterGroupDefinition(
            id: .wallpaperType,
            title: "Wallpaper Type",
            systemImage: "square.stack.3d.up",
            scopes: [.library, .discover],
            workshopTags: ["Scene", "Video", "Web"]
        ),
        SidebarFilterGroupDefinition(
            id: .ageRating,
            title: "Age Rating",
            systemImage: "person.badge.shield.checkmark",
            scopes: [.library, .discover],
            workshopTags: ["Everyone", "Questionable", "Mature"]
        ),
        SidebarFilterGroupDefinition(
            id: .genre,
            title: "Genre",
            systemImage: "theatermasks",
            scopes: [.library, .discover],
            workshopTags: [
                "Abstract", "Animal", "Anime", "Cartoon", "CGI", "Cyberpunk", "Fantasy",
                "Game", "Girls", "Guys", "Landscape", "Medieval", "Memes", "MMD", "Music",
                "Nature", "Pixel art", "Relaxing", "Retro", "Sci-Fi", "Sports", "Technology",
                "Television", "Vehicle", "Unspecified",
            ]
        ),
        SidebarFilterGroupDefinition(
            id: .resolution,
            title: "Resolution",
            systemImage: "aspectratio",
            scopes: [.library, .discover],
            workshopTags: resolutionWorkshopTags
        ),
        SidebarFilterGroupDefinition(
            id: .source,
            title: "Source",
            systemImage: "shippingbox",
            scopes: [.library],
            workshopTags: []
        ),
        SidebarFilterGroupDefinition(
            id: .dateAdded,
            title: "Date Added",
            systemImage: "calendar.badge.clock",
            scopes: [.library],
            workshopTags: []
        ),
    ]

    static let defaultExpandedGroups: Set<SidebarFilterGroupID> = [
        .showOnly,
    ]

    static func groups(for scope: SidebarFilterScope) -> [SidebarFilterGroupDefinition] {
        groups.filter { $0.isVisible(in: scope) }
    }

    static func group(_ id: SidebarFilterGroupID) -> SidebarFilterGroupDefinition {
        // Every enum case is deliberately represented in `groups` above.
        groups.first { $0.id == id }!
    }
}

@MainActor
@Observable
final class SidebarFilterExpansionState {
    private(set) var expandedGroups: Set<SidebarFilterGroupID>

    init(expandedGroups: Set<SidebarFilterGroupID> = SidebarFilterSchema.defaultExpandedGroups) {
        self.expandedGroups = expandedGroups
    }

    func isExpanded(_ group: SidebarFilterGroupID) -> Bool {
        expandedGroups.contains(group)
    }

    func setExpanded(_ isExpanded: Bool, for group: SidebarFilterGroupID) {
        if isExpanded {
            expandedGroups.insert(group)
        } else {
            expandedGroups.remove(group)
        }
    }
}
